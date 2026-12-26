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

/// @notice Prepaid storage escrow. Money in is accounted per contentHash;
/// committed media can NEVER be deleted by sweep/expiry (sweepAllowed=false
/// forever once committed). Expiry moves Active -> Grace -> ExportOnly:
/// new sales/key-release policy is D-STORAGE-EXPIRY, deletion is not an
/// option in any state. Prepay vests linearly: earned part is claimable
/// by owner/attestor, unearned part is withdrawable by payer any time
/// (paidUntil shrinks to match) — committed money is never locked forever
/// and never silently burned.
contract BavStorageLedger is IStorageAttestor {
    enum State { None, Prepaid, Active, Grace, ExportOnly }
    struct Entry { address payer; uint256 bytesStored; uint256 balance;
        uint256 paidUntil; uint256 graceUntil; bytes32 manifestHash;
        bool committed; State state;
        uint256 vestingAmount; uint256 vestingStart; uint256 claimable; }
    struct Attestation { address attestor; uint256 bytesStored; bytes32 manifestHash; uint256 asOf; }
    /// Ruling 20A: each prepay is its own linear-vesting tranche, so a
    /// renewal never dilutes/slows vesting of earlier money.
    struct Tranche { uint256 amount; uint256 start; uint256 end; }

    IERC20S public immutable usdc;
    address public owner;
    address public pendingOwner;
    address public attestor; // storage provider / scrubber signer role
    uint256 public pricePerByteYear; // USDC base units; D-STORAGE-PRICE
    uint256 public graceSeconds;     // D-STORAGE-GRACE, e.g. 90 days
    mapping(bytes32 => Entry) public entries;
    mapping(bytes32 => Tranche[]) internal _tranches;
    address public earnedPayee; // ruling 20A fixed payee, never first caller
    mapping(bytes32 => Attestation) internal _att;
    /// Ruling 44A: uncommitted storage claim expires; only attestor-
    /// verified committed manifest makes claim permanent. Tiny prepay
    /// cannot squat a hash forever.
    mapping(bytes32 => uint256) public claimExpiresAt;
    /// Exodus port (Medium 43/52, consistent with prospective pricing):
    /// price locks per contentHash at first prepay; later pricing
    /// changes apply to new hashes only. Bounds stop overflow quotes.
    mapping(bytes32 => uint256) public lockedPricePerByteYear;
    uint256 public constant CLAIM_TTL = 7 days;
    bool private _lock;
    /// Rulings 7-8: reserve floor the auto-pay may never breach.
    uint256 public constant RESERVE_USDC_MIN = 500_000; // 0.50 USDC
    uint256 public constant GOVERNANCE_DELAY = 2 days; // ruling 42A
    mapping(address => bool) public autoRenewEnabled; // payer opt-in
    address public pendingAttestor; uint256 public attestorEta;
    address public pendingEarnedPayee; uint256 public earnedPayeeEta;
    bool private _earnedPayeeWired;
    uint256 public pendingPricePerByteYear; uint256 public pendingGraceSeconds;
    uint256 public pricingEta;

    event Prepaid(bytes32 indexed contentHash, address indexed payer, uint256 amount, uint256 paidUntil);
    event Committed(bytes32 indexed contentHash, bytes32 manifestHash, uint256 bytesStored);
    event Renewed(bytes32 indexed contentHash, uint256 paidUntil);
    event Refunded(bytes32 indexed contentHash, address indexed to, uint256 amount);
    event StateChanged(bytes32 indexed contentHash, State state);
    event Attested(bytes32 indexed contentHash, address indexed attestor, uint256 bytesStored, bytes32 manifestHash);
    event AttestationChallenged(bytes32 indexed contentHash, address indexed challenger, bytes32 reasonHash);
    event Withdrawn(bytes32 indexed contentHash, address indexed to, uint256 amount, uint256 paidUntil);
    event EarnedClaimed(bytes32 indexed contentHash, address indexed to, uint256 amount);
    event OwnerProposed(address indexed pendingOwner);
    event AutoRenewSet(address indexed payer, bool enabled);
    event AutoRenewed(bytes32 indexed contentHash, address indexed payer, uint256 amount, uint256 paidUntil);
    event GovernanceProposed(bytes32 indexed what, address indexed who, uint256 eta);
    event OwnerAccepted(address indexed owner);
    event EarnedPayeeSet(address indexed payee);

    error NotOwner(); error ZeroAddr(); error BadAmount(); error NotPayer();
    error AlreadyCommitted(); error NotAttestor(); error Reentrant(); error NoEntry();
    error ReserveFloor(); error NotDue(); error Timelock();

    modifier onlyOwner() { if (msg.sender != owner) revert NotOwner(); _; }
    modifier nonReentrant() { if (_lock) revert Reentrant(); _lock = true; _; _lock = false; }

    constructor(address usdc_, uint256 pricePerByteYear_, uint256 graceSeconds_) {
        if (usdc_ == address(0) || pricePerByteYear_ == 0 || graceSeconds_ == 0) revert ZeroAddr();
        usdc = IERC20S(usdc_); owner = msg.sender; earnedPayee = msg.sender;
        pricePerByteYear = pricePerByteYear_; graceSeconds = graceSeconds_;
    }
    /// Ruling 42A governance: owner is a multisig; initial wiring is
    /// instant at deploy, every later rotation is timelocked + public.
    function setAttestor(address a) external onlyOwner {
        if (a == address(0)) revert ZeroAddr();
        if (attestor == address(0)) { attestor = a; return; }
        pendingAttestor = a; attestorEta = block.timestamp + GOVERNANCE_DELAY;
        emit GovernanceProposed("attestor", a, attestorEta);
    }
    function executeAttestorRotation() external onlyOwner {
        if (pendingAttestor == address(0) && attestorEta == 0) revert Timelock();
        if (block.timestamp < attestorEta) revert Timelock();
        attestor = pendingAttestor; pendingAttestor = address(0); attestorEta = 0;
    }
    function setEarnedPayee(address a) external onlyOwner {
        if (a == address(0)) revert ZeroAddr();
        if (!_earnedPayeeWired) {
            _earnedPayeeWired = true;
            earnedPayee = a; emit EarnedPayeeSet(a); return; // deploy wiring
        }
        pendingEarnedPayee = a; earnedPayeeEta = block.timestamp + GOVERNANCE_DELAY;
        emit GovernanceProposed("earnedPayee", a, earnedPayeeEta);
    }
    function executeEarnedPayeeRotation() external onlyOwner {
        if (pendingEarnedPayee == address(0) || block.timestamp < earnedPayeeEta)
            revert Timelock();
        earnedPayee = pendingEarnedPayee; pendingEarnedPayee = address(0);
        earnedPayeeEta = 0; emit EarnedPayeeSet(earnedPayee);
    }
    function trancheCount(bytes32 h) external view returns (uint256) { return _tranches[h].length; }
    function proposeOwner(address next) external onlyOwner {
        if (next == address(0)) revert ZeroAddr(); pendingOwner = next; emit OwnerProposed(next); }
    function acceptOwnership() external {
        if (msg.sender != pendingOwner) revert NotOwner();
        owner = msg.sender; pendingOwner = address(0); emit OwnerAccepted(owner); }
    function _settle(bytes32 contentHash, Entry storage e) internal {
        Tranche[] storage ts = _tranches[contentHash];
        for (uint256 i = 0; i < ts.length; i++) {
            Tranche storage t = ts[i];
            if (t.amount == 0) continue;
            if (block.timestamp >= t.end) {
                e.claimable += t.amount; e.vestingAmount -= t.amount; t.amount = 0;
            } else if (block.timestamp > t.start) {
                uint256 earned = t.amount - t.amount * (t.end - block.timestamp) / (t.end - t.start);
                e.claimable += earned; e.vestingAmount -= earned; t.amount -= earned;
                t.start = block.timestamp;
            }
        }
        e.vestingStart = block.timestamp;
    }
    function unearnedOf(bytes32 contentHash) external view returns (uint256 total) {
        Tranche[] storage ts = _tranches[contentHash];
        for (uint256 i = 0; i < ts.length; i++) {
            Tranche storage t = ts[i];
            if (t.amount == 0 || block.timestamp >= t.end) continue;
            total += block.timestamp <= t.start ? t.amount
                : t.amount * (t.end - block.timestamp) / (t.end - t.start);
        }
    }
    /// Pricing changes are timelocked (42A): propose, wait, execute.
    function setPricing(uint256 p, uint256 g) external onlyOwner {
        if (p == 0 || g == 0) revert BadAmount();
        pendingPricePerByteYear = p; pendingGraceSeconds = g;
        pricingEta = block.timestamp + GOVERNANCE_DELAY;
        emit GovernanceProposed("pricing", msg.sender, pricingEta);
    }
    function executePricing() external onlyOwner {
        if (pricingEta == 0 || block.timestamp < pricingEta) revert Timelock();
        pricePerByteYear = pendingPricePerByteYear;
        graceSeconds = pendingGraceSeconds; pricingEta = 0;
    }

    function _quote(uint256 price, uint256 bytesStored, uint256 years_)
        internal pure returns (uint256) {
        if (bytesStored == 0 || bytesStored > 1e12 || years_ == 0 || years_ > 100)
            revert BadAmount();
        return bytesStored * price * years_;
    }
    function quotePrepay(uint256 bytesStored, uint256 years_) public view returns (uint256) {
        return _quote(pricePerByteYear, bytesStored, years_);
    }
    /// Locked-price quote for an existing hash (fallback: current).
    function quotePrepayFor(bytes32 contentHash, uint256 bytesStored, uint256 years_)
        public view returns (uint256) {
        uint256 locked = lockedPricePerByteYear[contentHash];
        return _quote(locked == 0 ? pricePerByteYear : locked, bytesStored, years_);
    }
    function prepay(bytes32 contentHash, uint256 bytesStored, uint256 years_) external nonReentrant {
        if (contentHash == bytes32(0) || bytesStored == 0 || years_ == 0) revert BadAmount();
        Entry storage e = entries[contentHash];
        bool takeover = e.payer != address(0) && !e.committed
            && claimExpiresAt[contentHash] != 0
            && block.timestamp > claimExpiresAt[contentHash]
            && e.payer != msg.sender;
        // Expired squat takeover resets the price lock to current.
        uint256 amount = takeover ? quotePrepay(bytesStored, years_)
            : quotePrepayFor(contentHash, bytesStored, years_);
        if (takeover || lockedPricePerByteYear[contentHash] == 0)
            lockedPricePerByteYear[contentHash] = pricePerByteYear;
        uint256 refund = 0; address oldPayer = address(0);
        if (e.payer != address(0) && !e.committed
            && claimExpiresAt[contentHash] != 0
            && block.timestamp > claimExpiresAt[contentHash]
            && e.payer != msg.sender) {
            // Expired unverified claim: refund old payer unearned, reset.
            _settle(contentHash, e);
            refund = e.balance - e.claimable;
            oldPayer = e.payer; uint256 keepClaimable = e.claimable;
            delete _tranches[contentHash];
            entries[contentHash] = Entry(address(0),0,keepClaimable,0,0,bytes32(0),false,State.None,0,0,keepClaimable);
            e = entries[contentHash];
            // Refund transfer deferred to end (CEI): all state writes
            // complete before any external call in this function.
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
        _tranches[contentHash].push(Tranche(amount, base, e.paidUntil));
        e.graceUntil = e.paidUntil + graceSeconds;
        if (e.committed) e.state = State.Active;
        require(usdc.transferFrom(msg.sender, address(this), amount), "USDC");
        if (refund > 0) require(usdc.transfer(oldPayer, refund), "USDC");
        if (oldPayer != address(0)) emit Refunded(contentHash, oldPayer, refund);
        emit Prepaid(contentHash, msg.sender, amount, e.paidUntil);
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
        uint256 amount = quotePrepayFor(contentHash, e.bytesStored, years_);
        uint256 bal = usdc.balanceOf(e.payer);
        if (bal <= amount + RESERVE_USDC_MIN) revert ReserveFloor();
        if (usdc.allowance(e.payer, address(this)) < amount) revert ReserveFloor();
        _settle(contentHash, e);
        // CEI: state first; a failed pull reverts the whole renewal.
        e.balance += amount; e.vestingAmount += amount;
        uint256 base = e.paidUntil > block.timestamp ? e.paidUntil : block.timestamp;
        e.paidUntil = base + years_ * 365 days;
        _tranches[contentHash].push(Tranche(amount, base, e.paidUntil));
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
    function refundUnused(bytes32 contentHash) external nonReentrant {
        Entry storage e = entries[contentHash];
        if (e.payer != msg.sender) revert NotPayer();
        if (e.committed) revert AlreadyCommitted(); // committed prepay funds retention
        _settle(contentHash, e); // earned stays claimable to earnedPayee (20A)
        uint256 amount = e.balance - e.claimable; e.balance = e.claimable;
        e.paidUntil = 0; e.graceUntil = 0;
        e.vestingAmount = 0; e.vestingStart = 0;
        delete _tranches[contentHash];
        e.state = State.None; e.payer = address(0); e.bytesStored = 0;
        claimExpiresAt[contentHash] = 0;
        if (amount > 0) require(usdc.transfer(msg.sender, amount), "USDC");
        emit Refunded(contentHash, msg.sender, amount);
    }
    /// @notice Withdraw unearned prepay (committed or not). Earned part
    /// stays claimable; paidUntil/grace shrink proportionally. This is
    /// the withdrawal path — no burn, no forever lock.
    function withdrawUnearned(bytes32 contentHash, uint256 amount) external nonReentrant {
        Entry storage e = entries[contentHash];
        if (e.payer != msg.sender) revert NotPayer();
        _settle(contentHash, e);
        if (amount == 0 || amount > e.vestingAmount) revert BadAmount();
        // Reduce latest tranches first; a partially withdrawn tranche
        // keeps its vesting rate (end shrinks proportionally).
        uint256 left = amount;
        Tranche[] storage ts = _tranches[contentHash];
        for (uint256 i = ts.length; i > 0 && left > 0; i--) {
            Tranche storage t = ts[i - 1];
            if (t.amount == 0) continue;
            uint256 take = left < t.amount ? left : t.amount;
            uint256 remaining = t.amount - take;
            if (remaining == 0) { t.amount = 0; t.end = block.timestamp; }
            else {
                uint256 span = t.end > block.timestamp ? t.end - block.timestamp : 0;
                t.end = block.timestamp + span * remaining / t.amount;
                t.amount = remaining; t.start = block.timestamp;
            }
            left -= take;
        }
        e.vestingAmount -= amount; e.balance -= amount; e.vestingStart = block.timestamp;
        e.paidUntil = block.timestamp;
        for (uint256 i = 0; i < ts.length; i++)
            if (ts[i].amount > 0 && ts[i].end > e.paidUntil) e.paidUntil = ts[i].end;
        e.graceUntil = e.paidUntil + graceSeconds;
        if (e.committed) e.state = e.vestingAmount == 0 ? State.Grace : State.Active;
        require(usdc.transfer(msg.sender, amount), "USDC");
        emit Withdrawn(contentHash, msg.sender, amount, e.paidUntil);
    }
    function claimEarned(bytes32 contentHash) external nonReentrant {
        if (msg.sender != owner && msg.sender != attestor) revert NotAttestor();
        Entry storage e = entries[contentHash]; _settle(contentHash, e);
        uint256 amount = e.claimable; if (amount == 0) revert BadAmount();
        e.claimable = 0; e.balance -= amount;
        require(usdc.transfer(earnedPayee, amount), "USDC"); // 20A fixed payee
        emit EarnedClaimed(contentHash, earnedPayee, amount);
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
    mapping(address => Profile) public profiles;
    event ProfileSet(address indexed who, bytes32 indexed nameHash, bytes32 metadataHash);
    event NameReleased(address indexed who, bytes32 indexed nameHash);
    error NotOwner(); error BadSignature(); error StaleProfile(); error NoProfile();
    constructor() { owner = msg.sender; }
    function proposeOwner(address next) external {
        if (msg.sender != owner) revert NotOwner();
        if (next == address(0)) revert NotOwner(); pendingOwner = next; }
    function acceptOwnership() external {
        if (msg.sender != pendingOwner || pendingOwner == address(0)) revert NotOwner();
        owner = msg.sender; pendingOwner = address(0); }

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
