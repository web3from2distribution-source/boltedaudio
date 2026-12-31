// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import "./BavRestLibs.sol";

/// @title BavStorageLedger + BavProfileIdentity — layout 5,20,22 corrections
/// @notice Storage: prepaid ledger, grace, never-delete committed media.
/// Identity: signed profile metadata, address-first; ruling 48C no badge,
/// wallet is identity, duplicate names allowed. NOT deployed/live; policy decisions D-STORAGE-*,
/// D-IDENTITY-* in docs/DECISIONS.md. No secret/key material anywhere here.

interface IERC20S {
    function transferFrom(address f, address t, uint256 a) external returns (bool);
    function transfer(address t, uint256 a) external returns (bool);
    function balanceOf(address a) external view returns (uint256);
    function allowance(address o, address s) external view returns (uint256);
}

/// @notice Prepaid storage ledger. Money in is accounted per contentHash;
/// committed media can NEVER be deleted by sweep/expiry (sweepAllowed=false
/// forever once committed). Expiry moves Active -> Grace -> ExportOnly:
/// new sales/key-release policy is D-STORAGE-EXPIRY, deletion is not an
/// option in any state. Committed storage prepayments are
/// non-refundable; earned amounts vest linearly to the configured
/// payee. The one refund is an expired UNcommitted claim taken over
/// by another payer: unearned money is credited pull-pattern to the
/// prior payer (residual 2), never pushed during takeover. Registry
/// storage charges escrow here as committed entries (residual 4).
contract BavStorageLedger is IStorageAttestor {
    enum State { None, Prepaid, Active, Grace, ExportOnly }
    struct Entry { address payer; uint256 bytesStored; uint256 balance;
        uint256 paidUntil; uint256 graceUntil; bytes32 manifestHash;
        bool committed; State state;
        uint256 vestingAmount; uint256 vestingStart; uint256 claimable; }
    struct Attestation { address attestor; uint256 bytesStored; bytes32 manifestHash; uint256 asOf; }
    /// Ruling 20A: each prepay is its own linear-vesting tranche, so a
    /// renewal never dilutes/slows vesting of earlier money.
    struct Tranche { uint256 amount; uint256 start; uint256 end;
        uint256 released; } // residual 1: origin-fixed exact vesting

    IERC20S public immutable usdc;
    address public owner;
    address public pendingOwner;
    address public attestor; // storage provider / scrubber signer role
    uint256 public pricePerMbYear; // pinned, see CANON_PRICE
    uint256 public constant CANON_PRICE = 450; // fix 5: $0.45/GB-year, not governable
    uint256 public wiringDeadline; // fix 2
    uint256 public pendingOwnerEta; // fix 6
    uint256 public constant BYTES_PER_MB = 1_000_000;
    uint256 public constant MIN_STORAGE_USDC_PER_YEAR = 10_000; // $0.01, tax included
    bool public constant STORAGE_PRICE_INCLUDES_TAX = true;
    uint256 public constant STORAGE_GRACE_SECONDS = 90 days; // Mr. Redd 2026-12-27
    uint256 public graceSeconds;     // locked to STORAGE_GRACE_SECONDS
    mapping(bytes32 => Entry) public entries;
    mapping(bytes32 => Tranche[]) internal _tranches;
    address public earnedPayee; // ruling 20A fixed payee, never first caller
    mapping(bytes32 => Attestation) internal _att;
    /// Ruling 44A: uncommitted storage claim expires; only attestor-
    /// verified committed manifest makes claim permanent. Tiny prepay
    /// cannot squat a hash forever.
    mapping(bytes32 => uint256) public claimExpiresAt;
    /// Ruling 76: every prepayment/renewal uses the current prospective rate.
    uint256 public constant CLAIM_TTL = 7 days;
    bool private _lock;
    /// Rulings 7-8: reserve floor the auto-pay may never breach.
    uint256 public constant RESERVE_USDC_MIN = 500_000; // 0.50 USDC
    uint256 public constant GOVERNANCE_DELAY = 2 days; // ruling 42A
    mapping(address => bool) public autoRenewEnabled; // payer opt-in
    address public pendingAttestor; uint256 public attestorEta;
    address public pendingEarnedPayee; uint256 public earnedPayeeEta;
    /// Residual 4: only the wired registry may escrow creator storage
    /// charges via prepayFor. Wired instant inside the 7-day window,
    /// timelocked rotation after (same rule as attestor/payee).
    address public registry; address public pendingRegistry;
    uint256 public registryEta;
    /// Residual 2: pull-pattern unearned takeover refunds.
    mapping(address => uint256) public pendingUnearnedRefund;
    bool private _earnedPayeeWired;
    uint256 public pendingPricePerMbYear; uint256 public pendingGraceSeconds;
    uint256 public pricingEta;

    event Prepaid(bytes32 indexed contentHash, address indexed payer, uint256 amount, uint256 paidUntil);
    event Committed(bytes32 indexed contentHash, bytes32 manifestHash, uint256 bytesStored);
    event Renewed(bytes32 indexed contentHash, uint256 paidUntil);
    event StateChanged(bytes32 indexed contentHash, State state);
    event Attested(bytes32 indexed contentHash, address indexed attestor, uint256 bytesStored, bytes32 manifestHash);
    event AttestationChallenged(bytes32 indexed contentHash, address indexed challenger, bytes32 reasonHash);
    event EarnedClaimed(bytes32 indexed contentHash, address indexed to, uint256 amount);
    event OwnerProposed(address indexed pendingOwner);
    event AutoRenewSet(address indexed payer, bool enabled);
    event AutoRenewed(bytes32 indexed contentHash, address indexed payer, uint256 amount, uint256 paidUntil);
    event GovernanceProposed(bytes32 indexed what, address indexed who, uint256 eta);
    event OwnerAccepted(address indexed owner);
    event EarnedPayeeSet(address indexed payee);
    event ClaimTakeoverRefund(bytes32 indexed contentHash, address indexed priorPayer,
        uint256 unearnedRefunded, uint256 earnedRetained);
    event UnearnedRefundCredited(address indexed priorPayer, uint256 amount);
    event UnearnedRefundWithdrawn(address indexed payer, uint256 amount);
    event StorageEscrowed(bytes32 indexed escrowId, address indexed payer,
        uint256 bytesStored, uint256 amount, uint256 paidUntil, uint256 graceUntil);
    event RegistrySet(address indexed registry);

    error NotOwner(); error ZeroAddr(); error BadAmount(); error NotPayer();
    error AlreadyCommitted(); error NotAttestor(); error Reentrant(); error NoEntry();
    error ReserveFloor(); error NotDue(); error Timelock(); error NoRefund(); error NotRegistry();

    modifier onlyOwner() { if (msg.sender != owner) revert NotOwner(); _; }
    modifier nonReentrant() { if (_lock) revert Reentrant(); _lock = true; _; _lock = false; }

    constructor(address usdc_, uint256 pricePerMbYear_, uint256 graceSeconds_) {
        if (usdc_ == address(0) || pricePerMbYear_ != CANON_PRICE
            || graceSeconds_ != STORAGE_GRACE_SECONDS) revert ZeroAddr();
        usdc = IERC20S(usdc_); owner = msg.sender; earnedPayee = msg.sender;
        pricePerMbYear = pricePerMbYear_; graceSeconds = graceSeconds_;
        wiringDeadline = block.timestamp + 7 days;
    }
    /// Ruling 42A + 2026-12-27: owner is a 2-of-3 multisig (config
    /// placeholders in deploy/owner-config.json; signers TBD by Mr. Redd); initial wiring is
    /// instant at deploy, every later rotation is timelocked + public.
    function setAttestor(address a) external onlyOwner {
        if (a == address(0)) revert ZeroAddr();
        if (attestor == address(0) && block.timestamp <= wiringDeadline) {
            attestor = a; return; } // fix 2: later first-set is timelocked
        pendingAttestor = a; attestorEta = block.timestamp + GOVERNANCE_DELAY;
        emit GovernanceProposed("attestor", a, attestorEta);
    }
    function executeAttestorRotation() external onlyOwner {
        if (pendingAttestor == address(0) || attestorEta == 0) revert Timelock();
        if (block.timestamp < attestorEta
            || block.timestamp > attestorEta + 7 days) revert Timelock();
        attestor = pendingAttestor; pendingAttestor = address(0); attestorEta = 0;
    }
    function setEarnedPayee(address a) external onlyOwner {
        if (a == address(0)) revert ZeroAddr();
        if (!_earnedPayeeWired && block.timestamp <= wiringDeadline) {
            _earnedPayeeWired = true;
            earnedPayee = a; emit EarnedPayeeSet(a); return; // deploy wiring
        }
        pendingEarnedPayee = a; earnedPayeeEta = block.timestamp + GOVERNANCE_DELAY;
        emit GovernanceProposed("earnedPayee", a, earnedPayeeEta);
    }
    function executeEarnedPayeeRotation() external onlyOwner {
        if (pendingEarnedPayee == address(0) || block.timestamp < earnedPayeeEta
            || block.timestamp > earnedPayeeEta + 7 days)
            revert Timelock();
        earnedPayee = pendingEarnedPayee; _earnedPayeeWired = true;
        pendingEarnedPayee = address(0);
        earnedPayeeEta = 0; emit EarnedPayeeSet(earnedPayee);
    }
    function setRegistry(address a) external onlyOwner {
        if (a == address(0)) revert ZeroAddr();
        if (registry == address(0) && block.timestamp <= wiringDeadline) {
            registry = a; emit RegistrySet(a); return; }
        pendingRegistry = a; registryEta = block.timestamp + GOVERNANCE_DELAY;
        emit GovernanceProposed("registry", a, registryEta);
    }
    function executeRegistryRotation() external onlyOwner {
        if (pendingRegistry == address(0) || block.timestamp < registryEta
            || block.timestamp > registryEta + 7 days) revert Timelock();
        registry = pendingRegistry; pendingRegistry = address(0); registryEta = 0;
        emit RegistrySet(registry);
    }
    function cancelRegistryProposal() external onlyOwner {
        pendingRegistry = address(0); registryEta = 0; }
    function trancheCount(bytes32 h) external view returns (uint256) { return _tranches[h].length; }
    function proposeOwner(address next) external onlyOwner {
        if (next == address(0)) revert ZeroAddr();
        pendingOwner = next; pendingOwnerEta = block.timestamp + 7 days;
        emit OwnerProposed(next); }
    function cancelOwnerProposal() external onlyOwner {
        pendingOwner = address(0); pendingOwnerEta = 0; }
    function cancelAttestorProposal() external onlyOwner {
        pendingAttestor = address(0); attestorEta = 0; }
    function cancelEarnedPayeeProposal() external onlyOwner {
        pendingEarnedPayee = address(0); earnedPayeeEta = 0; }
    function cancelPricingProposal() external onlyOwner {
        pendingPricePerMbYear = 0; pendingGraceSeconds = 0; pricingEta = 0; }
    function acceptOwnership() external {
        if (msg.sender != pendingOwner || block.timestamp > pendingOwnerEta)
            revert NotOwner();
        owner = msg.sender; pendingOwner = address(0); pendingOwnerEta = 0;
        emit OwnerAccepted(owner); }
    /// Residual 1: earned is always floor(amount * elapsed / duration)
    /// from the tranche ORIGIN, minus already-released. Repeated
    /// settles can never accelerate vesting by re-basing/rounding.
    function _earnedOf(Tranche storage t) internal view returns (uint256) {
        if (block.timestamp <= t.start) return 0;
        if (block.timestamp >= t.end) return t.amount;
        return t.amount * (block.timestamp - t.start) / (t.end - t.start);
    }
    function _settle(bytes32 contentHash, Entry storage e) internal {
        Tranche[] storage ts = _tranches[contentHash];
        for (uint256 i = 0; i < ts.length; i++) {
            Tranche storage t = ts[i];
            uint256 earnedTotal = _earnedOf(t);
            if (earnedTotal > t.released) {
                uint256 earned = earnedTotal - t.released;
                t.released = earnedTotal;
                e.claimable += earned; e.vestingAmount -= earned;
            }
        }
        e.vestingStart = block.timestamp;
    }
    function unearnedOf(bytes32 contentHash) external view returns (uint256 total) {
        Tranche[] storage ts = _tranches[contentHash];
        for (uint256 i = 0; i < ts.length; i++) {
            Tranche storage t = ts[i];
            uint256 earnedTotal = _earnedOf(t);
            uint256 settled = earnedTotal > t.released ? earnedTotal : t.released;
            total += t.amount - settled;
        }
    }
    /// Pricing changes are timelocked (42A): propose, wait, execute.
    function setPricing(uint256 p, uint256 g) external onlyOwner {
        if (p != CANON_PRICE || g != STORAGE_GRACE_SECONDS) revert BadAmount();
        // fix 5: price AND grace pinned; a different rate is a new deployment
        pendingPricePerMbYear = p; pendingGraceSeconds = g;
        pricingEta = block.timestamp + GOVERNANCE_DELAY;
        emit GovernanceProposed("pricing", msg.sender, pricingEta);
    }
    function executePricing() external onlyOwner {
        if (pricingEta == 0 || block.timestamp < pricingEta
            || block.timestamp > pricingEta + 7 days) revert Timelock();
        pricePerMbYear = pendingPricePerMbYear;
        graceSeconds = pendingGraceSeconds; pricingEta = 0;
    }

    function _quote(uint256 price, uint256 bytesStored, uint256 years_)
        internal pure returns (uint256) {
        if (bytesStored == 0 || bytesStored > 1e12 || years_ == 0 || years_ > 100)
            revert BadAmount();
        uint256 megabytes = bytesStored / BYTES_PER_MB
            + (bytesStored % BYTES_PER_MB == 0 ? 0 : 1);
        uint256 amount = megabytes * price * years_;
        uint256 minimum = MIN_STORAGE_USDC_PER_YEAR * years_;
        return amount < minimum ? minimum : amount;
    }
    function quotePrepay(uint256 bytesStored, uint256 years_) public view returns (uint256) {
        return _quote(pricePerMbYear, bytesStored, years_);
    }
    function prepay(bytes32 contentHash, uint256 bytesStored, uint256 years_) external nonReentrant {
        if (contentHash == bytes32(0) || bytesStored == 0 || years_ == 0) revert BadAmount();
        Entry storage e = entries[contentHash];
        bool takeover = e.payer != address(0) && !e.committed
            && claimExpiresAt[contentHash] != 0
            && block.timestamp > claimExpiresAt[contentHash]
            && e.payer != msg.sender;
        uint256 amount = quotePrepay(bytesStored, years_);
        if (takeover) {
            // Fix 1 + residual 2: settle earned to claimable; CREDIT
            // the unearned remainder pull-pattern to the prior payer.
            // A blacklisted/contract prior payer can never block the
            // takeover; they withdraw when able.
            address priorPayer = e.payer;
            _settle(contentHash, e);
            uint256 unearned = 0;
            Tranche[] storage ts = _tranches[contentHash];
            for (uint256 i = 0; i < ts.length; i++) unearned += ts[i].amount - ts[i].released;
            uint256 retained = e.claimable;
            delete _tranches[contentHash];
            entries[contentHash] = Entry(address(0),0,retained,0,0,bytes32(0),false,State.None,0,0,retained);
            e = entries[contentHash];
            if (unearned > 0) {
                pendingUnearnedRefund[priorPayer] += unearned;
                emit UnearnedRefundCredited(priorPayer, unearned);
            }
            emit ClaimTakeoverRefund(contentHash, priorPayer, unearned, retained);
        }
        if (e.payer == address(0)) { e.payer = msg.sender; e.bytesStored = bytesStored; e.state = State.Prepaid; }
        else {
            if (e.payer != msg.sender) revert NotPayer();
            if (e.bytesStored != bytesStored) revert BadAmount();
        }
        if (!e.committed) claimExpiresAt[contentHash] = block.timestamp + CLAIM_TTL;
        _settle(contentHash, e);
        // CEI: state first; a failed pull reverts the whole prepay.
        e.balance += amount; e.vestingAmount += amount;
        if (e.vestingStart == 0) e.vestingStart = block.timestamp;
        uint256 base = e.paidUntil > block.timestamp ? e.paidUntil : block.timestamp;
        e.paidUntil = base + years_ * 365 days;
        _tranches[contentHash].push(Tranche(amount, base, e.paidUntil, 0));
        e.graceUntil = e.paidUntil + graceSeconds;
        if (e.committed) e.state = State.Active;
        require(usdc.transferFrom(msg.sender, address(this), amount), "USDC");
        emit Prepaid(contentHash, msg.sender, amount, e.paidUntil);
    }
    /// Residual 2: prior payer pulls their credited unearned refund.
    /// Committed storage stays non-refundable (refundUnused reverts).
    function withdrawUnearnedRefund() external nonReentrant returns (uint256 amount) {
        amount = pendingUnearnedRefund[msg.sender];
        if (amount == 0) revert NoRefund();
        pendingUnearnedRefund[msg.sender] = 0;
        require(usdc.transfer(msg.sender, amount), "USDC");
        emit UnearnedRefundWithdrawn(msg.sender, amount);
    }
    /// Residual 4: registry escrows one creator storage charge as a
    /// COMMITTED entry: paidUntil/grace/never-delete apply from birth,
    /// amount vests linearly to earnedPayee, creator==treasury pays
    /// like everyone (no free self-leg). Pulls USDC from the payer
    /// (app approves THIS ledger for storage actions). escrowId is
    /// unique per registry charge; committed reuse reverts. A squatted
    /// UNcommitted entry on the predictable escrowId gets takeover
    /// treatment (earned retained, unearned pull-credited) so a
    /// stranger can never block a registry charge. One year only.
    function prepayFor(bytes32 escrowId, address payer, uint256 bytesStored,
        uint256 years_) external nonReentrant returns (uint256 amount) {
        if (msg.sender != registry) revert NotRegistry();
        if (escrowId == bytes32(0) || payer == address(0) || years_ != 1)
            revert BadAmount();
        Entry storage e = entries[escrowId];
        uint256 retained = 0;
        if (e.payer != address(0)) {
            if (e.committed) revert AlreadyCommitted();
            address priorPayer = e.payer;
            _settle(escrowId, e);
            uint256 unearned = 0;
            Tranche[] storage ts = _tranches[escrowId];
            for (uint256 i = 0; i < ts.length; i++)
                unearned += ts[i].amount - ts[i].released;
            retained = e.claimable;
            delete _tranches[escrowId];
            claimExpiresAt[escrowId] = 0;
            if (unearned > 0) {
                pendingUnearnedRefund[priorPayer] += unearned;
                emit UnearnedRefundCredited(priorPayer, unearned);
            }
            emit ClaimTakeoverRefund(escrowId, priorPayer, unearned, retained);
        }
        amount = quotePrepay(bytesStored, years_);
        uint256 paidUntil = block.timestamp + years_ * 365 days;
        entries[escrowId] = Entry(payer, bytesStored, amount + retained,
            paidUntil, paidUntil + graceSeconds, escrowId, true,
            State.Active, amount, block.timestamp, retained);
        _tranches[escrowId].push(Tranche(amount, block.timestamp, paidUntil, 0));
        require(usdc.transferFrom(payer, address(this), amount), "USDC");
        emit Prepaid(escrowId, payer, amount, paidUntil);
        emit Committed(escrowId, escrowId, bytesStored);
        emit StorageEscrowed(escrowId, payer, bytesStored, amount,
            paidUntil, paidUntil + graceSeconds);
    }
    /// Rulings 7-8 reserve auto-pay: payer opts in once and grants a
    /// bounded USDC allowance; funds stay in the payer's wallet (no
    /// custody) until yearly storage is due. Anyone may trigger the
    /// due payment; it can never pull early, never exceed the exact
    /// quote, and never breach the 0.50 USDC reserve floor. Revoke by
    /// disabling here or reducing the allowance to zero in the wallet.
    function setAutoRenew(bool enabled) external {
        autoRenewEnabled[msg.sender] = enabled;
        emit AutoRenewSet(msg.sender, enabled);
    }
    function autoRenew(bytes32 contentHash, uint256 years_) external nonReentrant {
        Entry storage e = entries[contentHash];
        if (e.payer == address(0)) revert NoEntry();
        if (!autoRenewEnabled[e.payer]) revert NotPayer();
        // Yearly fee only: a keeper may never pull multi-year amounts
        // against the payer's allowance in one trigger (Slither audit).
        if (years_ != 1) revert BadAmount();
        if (block.timestamp < e.paidUntil) revert NotDue(); // due only
        uint256 amount = quotePrepay(e.bytesStored, years_);
        uint256 bal = usdc.balanceOf(e.payer);
        if (bal <= amount + RESERVE_USDC_MIN) revert ReserveFloor();
        if (usdc.allowance(e.payer, address(this)) < amount) revert ReserveFloor();
        _settle(contentHash, e);
        // CEI: state first; a failed pull reverts the whole renewal.
        e.balance += amount; e.vestingAmount += amount;
        uint256 base = e.paidUntil > block.timestamp ? e.paidUntil : block.timestamp;
        e.paidUntil = base + years_ * 365 days;
        _tranches[contentHash].push(Tranche(amount, base, e.paidUntil, 0));
        e.graceUntil = e.paidUntil + graceSeconds;
        if (e.committed) e.state = State.Active;
        require(usdc.transferFrom(e.payer, address(this), amount), "USDC");
        emit AutoRenewed(contentHash, e.payer, amount, e.paidUntil);
        emit Prepaid(contentHash, e.payer, amount, e.paidUntil);
    }
    /// @notice Manifest-last commit marker: from here, never-delete applies.
    function markCommitted(bytes32 contentHash, bytes32 manifestHash, uint256 bytesStored) external {
        if (msg.sender != attestor && msg.sender != owner) revert NotAttestor();
        Entry storage e = entries[contentHash];
        if (e.payer == address(0)) revert NoEntry();
        if (e.committed) revert AlreadyCommitted();
        if (manifestHash == bytes32(0) || bytesStored != e.bytesStored) revert BadAmount();
        e.committed = true; e.manifestHash = manifestHash; e.bytesStored = bytesStored;
        claimExpiresAt[contentHash] = 0; // verified claim permanent
        e.state = block.timestamp <= e.paidUntil ? State.Active : State.Grace;
        emit Committed(contentHash, manifestHash, bytesStored);
    }
    function refreshState(bytes32 contentHash) public returns (State) {
        Entry storage e = entries[contentHash];
        if (!e.committed) return e.state;
        State s = block.timestamp <= e.paidUntil ? State.Active
            : block.timestamp <= e.graceUntil ? State.Grace : State.ExportOnly;
        if (s != e.state) { e.state = s; emit StateChanged(contentHash, s); }
        return s;
    }
    /// @notice The never-delete rule, as a view sweep code must consult.
    function sweepAllowed(bytes32 contentHash) external view returns (bool) {
        return !entries[contentHash].committed;
    }
    function refundUnused(bytes32) external pure {
        revert NoRefund();
    }
    function withdrawUnearned(bytes32, uint256) external pure {
        revert NoRefund();
    }
    function claimEarned(bytes32 contentHash) external nonReentrant {
        if (msg.sender != owner && msg.sender != attestor) revert NotAttestor();
        Entry storage e = entries[contentHash]; _settle(contentHash, e);
        uint256 amount = e.claimable; if (amount == 0) revert BadAmount();
        e.claimable = 0; e.balance -= amount;
        require(usdc.transfer(earnedPayee, amount), "USDC"); // 20A fixed payee
        emit EarnedClaimed(contentHash, earnedPayee, amount);
    }
    /// Batch earned claim: many small escrow entries (covers/tracklists
    /// at the $0.01 minimum) would strand dust if claimed one by one.
    function claimEarnedBatch(bytes32[] calldata contentHashes)
        external nonReentrant returns (uint256 total) {
        if (msg.sender != owner && msg.sender != attestor) revert NotAttestor();
        for (uint256 i = 0; i < contentHashes.length; i++) {
            Entry storage e = entries[contentHashes[i]];
            _settle(contentHashes[i], e);
            uint256 amount = e.claimable;
            if (amount == 0) continue;
            e.claimable = 0; e.balance -= amount; total += amount;
            emit EarnedClaimed(contentHashes[i], earnedPayee, amount);
        }
        if (total == 0) revert BadAmount();
        require(usdc.transfer(earnedPayee, total), "USDC");
    }
    function attestStored(bytes32 contentHash, uint256 bytesStored, bytes32 manifestHash, uint256 asOf)
        external returns (bool) {
        if (msg.sender != attestor) revert NotAttestor();
        Entry storage e = entries[contentHash];
        if (!e.committed) revert NoEntry();
        if (manifestHash != e.manifestHash || bytesStored != e.bytesStored) revert BadAmount();
        if (asOf == 0 || asOf > block.timestamp) revert BadAmount();
        _att[contentHash] = Attestation(msg.sender, bytesStored, manifestHash, asOf);
        emit Attested(contentHash, msg.sender, bytesStored, manifestHash);
        return true;
    }
    function lastAttestation(bytes32 contentHash) external view
        returns (address, uint256, bytes32, uint256) {
        Attestation storage a = _att[contentHash];
        return (a.attestor, a.bytesStored, a.manifestHash, a.asOf);
    }
    function challengeAttestation(bytes32 contentHash, bytes32 reasonHash) external {
        emit AttestationChallenged(contentHash, msg.sender, reasonHash);
    }
}

/// @notice Signed profile metadata (layout 22). Ruling 40C (Mr. Redd,
/// 2026-12-25): duplicate display names allowed; WALLET ADDRESS is the
/// identity, name is only a label. No first-claim name squatting.
/// Ruling 48C: NO verified badge; wallet profile is identity.
contract BavProfileIdentity {
    struct Profile { bytes32 nameHash; string avatarURI; bytes32 metadataHash;
        uint256 updatedAt; }
    address public owner;
    address public pendingOwner;
    uint256 public pendingOwnerEta; // fix 6
    mapping(address => Profile) public profiles;
    event OwnerProposed(address indexed pendingOwner);
    event OwnerAccepted(address indexed owner);
    event ProfileSet(address indexed who, bytes32 indexed nameHash, bytes32 metadataHash);
    event NameReleased(address indexed who, bytes32 indexed nameHash);
    error NotOwner(); error BadSignature(); error StaleProfile(); error NoProfile();
    constructor() { owner = msg.sender; }
    function proposeOwner(address next) external {
        if (msg.sender != owner) revert NotOwner();
        if (next == address(0)) revert NotOwner();
        pendingOwner = next; pendingOwnerEta = block.timestamp + 7 days;
        emit OwnerProposed(next); }
    function cancelOwnerProposal() external {
        if (msg.sender != owner) revert NotOwner();
        pendingOwner = address(0); pendingOwnerEta = 0; }
    function acceptOwnership() external {
        if (msg.sender != pendingOwner || pendingOwner == address(0)
            || block.timestamp > pendingOwnerEta) revert NotOwner();
        owner = msg.sender; pendingOwner = address(0); pendingOwnerEta = 0;
        emit OwnerAccepted(owner); }

    function profileDigest(address who, bytes32 nameHash, bytes32 metadataHash, uint256 expiry)
        public view returns (bytes32) {
        return keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32",
            keccak256(abi.encode("BAV-PROFILE-v2", who, nameHash, metadataHash,
                block.chainid, address(this), expiry))));
    }
    function setProfile(bytes32 nameHash, string calldata avatarURI, bytes32 metadataHash,
        uint256 expiry, bytes calldata sig) external {
        if (block.timestamp > expiry) revert StaleProfile();
        if (nameHash == bytes32(0) || bytes(avatarURI).length > 512) revert BadSignature();
        if (sig.length != 65) revert BadSignature();
        bytes32 r; bytes32 s; uint8 v;
        assembly { r := calldataload(sig.offset) s := calldataload(add(sig.offset, 32))
            v := byte(0, calldataload(add(sig.offset, 64))) }
        if (v != 27 && v != 28) revert BadSignature();
        if (uint256(s) > 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0)
            revert BadSignature();
        if (ecrecover(profileDigest(msg.sender, nameHash, metadataHash, expiry), v, r, s) != msg.sender)
            revert BadSignature();
        profiles[msg.sender] = Profile(nameHash, avatarURI, metadataHash, block.timestamp);
        emit ProfileSet(msg.sender, nameHash, metadataHash);
    }
    function releaseName() external {
        bytes32 old = profiles[msg.sender].nameHash;
        profiles[msg.sender].nameHash = bytes32(0);
        emit NameReleased(msg.sender, old);
    }
}
