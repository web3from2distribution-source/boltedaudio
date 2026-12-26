// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import "./BavRestLibs.sol";

/// @title BavStorageLedger + BavProfileIdentity — layout 5,20,22 corrections
/// @notice Storage: prepaid ledger, grace, never-delete committed media.
/// Identity: signed profile metadata, address-first, verified badge separate
/// from a self-chosen name. NOT deployed/live; policy decisions D-STORAGE-*,
/// D-IDENTITY-* in docs/DECISIONS.md. No secret/key material anywhere here.
interface IERC20S { function decimals() external view returns (uint8);
    function transferFrom(address f, address t, uint256 a) external returns (bool);
    function transfer(address t, uint256 a) external returns (bool);
    function balanceOf(address a) external view returns (uint256);
    function allowance(address o, address s) external view returns (uint256);
}
/// @notice Mr Redd ruling5 (concluded, supersedes 3A withdrawal): artist prepays 1yr at $0.45/GB/yr
/// at registration before commit/mint (mintReady gate); holders owe NO per-copy
/// storage contract; ongoing storage is artist/platform cost, never charged to holders.
/// Committed media can NEVER be deleted by sweep/expiry (sweepAllowed=false
/// forever once committed). Expiry moves Active -> Grace -> ExportOnly.
/// Prepay vests linearly: earned part is claimable; unearned EXCESS above the
/// locked first prepaid year is withdrawable (paidUntil shrinks to match).
/// HIGH fixes in this revision:
/// - Commit timing: commit within COMMIT_WINDOW of first prepay; locked year
///   runs from first prepay, so an exact 1yr prepay is committable all window
///   (previously only in the same second as prepay).
/// - mintReady expiry: only inside MINT_WINDOW after commit and while
///   paidUntil is future; stale commits re-commit same manifest/bytes only
///   with a fresh locked year prepaid.
/// - Payer squat: uncommitted reservation expires after COMMIT_WINDOW; a new
///   payer may take over (old payer refunded UNEARNED part, earned stays
///   claimable); attestor may release an uncommitted reservation any time on
///   the same terms. Wrong bytesStored cannot lock a hash forever.
/// - Full refund / hash reuse: refundUnused returns unearned only, never the
///   full balance, never deletes a committed entry; committed hash can never
///   be re-registered fresh (everCommitted tombstone).
/// - Fee avoidance: attestor-verified bytesStored at commit; withdrawUnearned
///   shrinks paidUntil and cannot cut the locked year; quote rounds up;
///   fee-on-transfer underpayment reverts.
/// - Attestor claim: claimEarned pays owner whoever triggers it; attestor
///   cannot claim to itself. markCommitted is attestor-only.
contract BavStorageLedger is IStorageAttestor {
    address public constant CREATOR = 0x118Fc9f45223FF1D2a0D4631E141938b2160BB27;
    enum State { None, Prepaid, Active, Grace, ExportOnly }
    struct Entry { address payer; uint256 bytesStored; uint256 balance;
        uint256 paidUntil; uint256 graceUntil; bytes32 manifestHash;
        bool committed; State state;
        uint256 vestingAmount; uint256 vestingStart; uint256 claimable; uint256 committedAt;
        uint256 firstPrepaidAt; uint256 lockUntil; }
    struct Attestation { address attestor; uint256 bytesStored; bytes32 manifestHash; uint256 asOf; }
    IERC20S public immutable usdc;
    address public constant owner = CREATOR; // pinned, no transfer path
    address public attestor; // storage provider / scrubber signer role
    uint256 public pricePerByteYear; uint256 public constant PRICE_SCALE = 20000; uint256 public constant GB_BYTES = 1_000_000_000; uint256 public constant PRICE_PER_GB_YEAR = 450000; // $0.45/GB/yr, 6dp
    uint256 public graceSeconds;     // D-STORAGE-GRACE, e.g. 90 days
    uint256 public constant COMMIT_WINDOW = 30 days;
    uint256 public constant MINT_WINDOW = 30 days;
    mapping(bytes32 => Entry) public entries;
    mapping(bytes32 => bool) public everCommitted;
    mapping(bytes32 => Attestation) internal _att;
    bool private _lock;
    event Prepaid(bytes32 indexed contentHash, address indexed payer, uint256 amount, uint256 paidUntil);
    event Committed(bytes32 indexed contentHash, bytes32 manifestHash, uint256 bytesStored);
    event Renewed(bytes32 indexed contentHash, uint256 paidUntil);
    event Refunded(bytes32 indexed contentHash, address indexed to, uint256 amount);
    event StateChanged(bytes32 indexed contentHash, State state);
    event Attested(bytes32 indexed contentHash, address indexed attestor, uint256 bytesStored, bytes32 manifestHash);
    event AttestationChallenged(bytes32 indexed contentHash, address indexed challenger, bytes32 reasonHash);
    event Withdrawn(bytes32 indexed contentHash, address indexed to, uint256 amount, uint256 paidUntil);
    event EarnedClaimed(bytes32 indexed contentHash, address indexed to, uint256 amount);
    event ReservationReleased(bytes32 indexed contentHash, address indexed oldPayer, uint256 unearnedRefunded);
    error NotOwner(); error ZeroAddr(); error BadDecimals(); error BadAmount(); error NotPayer();
    error AlreadyCommitted(); error NotAttestor(); error Reentrant(); error NoEntry();
    error StaleCommit(); error HashAlreadyUsed();
    modifier onlyOwner() { if (msg.sender != owner) revert NotOwner(); _; }
    modifier nonReentrant() { if (_lock) revert Reentrant(); _lock = true; _; _lock = false; }
    constructor(address usdc_, uint256 pricePerByteYear_, uint256 graceSeconds_) {
        if (usdc_ == address(0)) revert ZeroAddr(); if (IERC20S(usdc_).decimals() != 6) revert BadDecimals(); // 56
        if (pricePerByteYear_ == 0 || graceSeconds_ == 0) revert BadAmount();
        usdc = IERC20S(usdc_);
        pricePerByteYear = pricePerByteYear_; graceSeconds = graceSeconds_;
    }
        // Rulings 6A-12 (see docs/rebuild/STORAGE-RULING5.md): grace every lapse (8B), never-delete
    // reserve, $0.02 send-cover earmark, sponsor explicit, prospective price.
    uint256 public constant SEND_COVER = 20000; // $0.02 in USDC micro-units
    mapping(bytes32 => bool) public graceUsed;
    mapping(bytes32 => uint256) public lockedPricePerByteYear;
    mapping(bytes32 => uint256) public neverDeleteReserve;
    mapping(bytes32 => address) public sponsorOf;
    mapping(bytes32 => uint256) public sponsorUnearned;
    mapping(bytes32 => uint256) public lockedGraceSeconds;
    event NeverDeleteReserveFunded(bytes32 indexed h, address indexed from, uint256 amount);
    event SponsorRecorded(bytes32 indexed h, address indexed sponsor);
    event NeverDeleteReserveSpent(bytes32 indexed h, address indexed to, uint256 amount);
    function mintReadyVersioned(bytes32 h, uint256 version) external view returns (bool) {
        return version == 1 && mintReady(h); // unknown hash version fails closed
    }
    function deletionEligible(bytes32 h) external view returns (bool) {
        Entry storage e = entries[h];
        return !everCommitted[h] && !e.committed && e.paidUntil != 0 && block.timestamp > e.graceUntil;
    }
    function fundNeverDeleteReserve(bytes32 contentHash, uint256 amount) external nonReentrant {
        if (contentHash == bytes32(0) || amount == 0) revert BadAmount();
        uint256 beforeBal = usdc.balanceOf(address(this));
        require(usdc.transferFrom(msg.sender, address(this), amount), "USDC");
        if (usdc.balanceOf(address(this)) - beforeBal != amount) revert BadAmount();
        neverDeleteReserve[contentHash] += amount;
        emit NeverDeleteReserveFunded(contentHash, msg.sender, amount);
    }
    function fundSendCover(bytes32 contentHash) external nonReentrant {
        uint256 beforeBal = usdc.balanceOf(address(this));
        require(usdc.transferFrom(msg.sender, address(this), SEND_COVER), "USDC");
        if (usdc.balanceOf(address(this)) - beforeBal != SEND_COVER) revert BadAmount();
        neverDeleteReserve[contentHash] += SEND_COVER;
        emit NeverDeleteReserveFunded(contentHash, msg.sender, SEND_COVER);
    }
    function sendCoverPresentation() external pure returns (uint256 amount, bool earmarkedToNeverDeleteReserve) {
        return (SEND_COVER, true);
    }
    function spendNeverDeleteReserve(bytes32 contentHash, uint256 amount, address to) external onlyOwner nonReentrant {
        if (amount == 0 || amount > neverDeleteReserve[contentHash] || to == address(0)) revert BadAmount();
        neverDeleteReserve[contentHash] -= amount; emit NeverDeleteReserveSpent(contentHash, to, amount);
        if (!usdc.transfer(to, amount)) revert BadAmount();
    }
function setAttestor(address a) external onlyOwner { if (a == address(0)) revert ZeroAddr(); attestor = a; }
    function _settle(Entry storage e, bytes32 contentHash) internal {
        uint256 v = e.vestingAmount;
        if (v == 0 || e.vestingStart == 0) return;
        uint256 earned;
        if (block.timestamp >= e.paidUntil) earned = v;
        else if (block.timestamp > e.vestingStart) earned = v - (v * (e.paidUntil - block.timestamp)) / (e.paidUntil - e.vestingStart);
        if (earned > 0) {
            uint256 su = sponsorUnearned[contentHash];
            if (su > 0) sponsorUnearned[contentHash] = su - (su * earned) / v;
            e.claimable += earned;
            e.vestingAmount = v - earned;
        }
        e.vestingStart = block.timestamp;
    }
    function unearnedOf(bytes32 contentHash) external view returns (uint256) {
        Entry storage e = entries[contentHash];
        if (e.vestingAmount == 0 || block.timestamp >= e.paidUntil) return 0;
        if (block.timestamp <= e.vestingStart) return e.vestingAmount;
        return e.vestingAmount * (e.paidUntil - block.timestamp) / (e.paidUntil - e.vestingStart);
    }
    function setPricing(uint256 p, uint256 g) external onlyOwner {
        if (p == 0 || g == 0) revert BadAmount(); pricePerByteYear = p; graceSeconds = g; }
    uint256 public constant MAX_PREPAY_YEARS = 100;
    uint256 public constant MAX_PREPAY_BYTES = 1000000000000;
    function _checkPrepayBounds(uint256 b, uint256 y) internal pure { if (b==0||y==0||y>MAX_PREPAY_YEARS||b>MAX_PREPAY_BYTES) revert BadAmount(); }
    /// Medium 43: quote at locked price prepay charges for h (UI must use this, not quotePrepay, once locked).
    function quotePrepayFor(bytes32 h, uint256 bytesStored, uint256 years_) public view returns (uint256) { _checkPrepayBounds(bytesStored, years_); uint256 p = lockedPricePerByteYear[h]; if (p==0) p = pricePerByteYear; uint256 n = bytesStored * p * years_; return (n + PRICE_SCALE - 1) / PRICE_SCALE; }
    function quotePrepay(uint256 bytesStored, uint256 years_) public view returns (uint256) { _checkPrepayBounds(bytesStored, years_);
        uint256 n = bytesStored * pricePerByteYear * years_; return (n + PRICE_SCALE - 1) / PRICE_SCALE; // ceil: $0.45/GB/yr at pricePerByteYear=9
    }
    function _clearReservation(Entry storage e, bytes32 contentHash) internal {
        e.payer = address(0); e.bytesStored = 0; e.paidUntil = 0; e.graceUntil = 0;
        e.vestingAmount = 0; e.firstPrepaidAt = 0; e.state = State.None;
        delete lockedPricePerByteYear[contentHash];
        delete sponsorOf[contentHash];
        delete sponsorUnearned[contentHash];
        delete lockedGraceSeconds[contentHash];
    }
    function _releaseUncommitted(bytes32 contentHash, Entry storage e) internal returns (uint256 amount) {
        _settle(e, contentHash);
        amount = e.vestingAmount;
        address oldPayer = e.payer;
        e.balance -= amount;
        _clearReservation(e, contentHash);
        emit ReservationReleased(contentHash, oldPayer, amount);
        if (amount > 0) require(usdc.transfer(oldPayer, amount), "USDC");
    }
    /// @notice Attestor release of a squatted/wrong-size uncommitted reservation.
    /// Unearned funds return to the old payer; attestor receives nothing.
    function releaseUncommitted(bytes32 contentHash) external nonReentrant {
        if (msg.sender != attestor) revert NotAttestor();
        Entry storage e = entries[contentHash];
        if (e.payer == address(0)) revert NoEntry();
        if (e.committed || everCommitted[contentHash]) revert AlreadyCommitted();
        _releaseUncommitted(contentHash, e);
    }
    function prepay(bytes32 contentHash, uint256 bytesStored, uint256 years_) external nonReentrant {
        if (contentHash == bytes32(0)) revert BadAmount(); _checkPrepayBounds(bytesStored, years_);
        if (lockedPricePerByteYear[contentHash]==0) lockedPricePerByteYear[contentHash]=pricePerByteYear; uint256 amount = (bytesStored * lockedPricePerByteYear[contentHash] * years_ + PRICE_SCALE - 1) / PRICE_SCALE;
        Entry storage e = entries[contentHash];
        if (e.payer != address(0) && e.payer != msg.sender && e.committed && block.timestamp > e.paidUntil) { if (sponsorOf[contentHash] != address(0) && sponsorOf[contentHash] != msg.sender && sponsorUnearned[contentHash] > 0) revert NotPayer();
            sponsorOf[contentHash]=msg.sender; emit SponsorRecorded(contentHash,msg.sender); } else if (e.payer != address(0) && e.payer != msg.sender) {
            bool expiredReservation = !e.committed && !everCommitted[contentHash]
                && block.timestamp > e.firstPrepaidAt + COMMIT_WINDOW;
            if (!expiredReservation) revert NotPayer(); // no stranger top-up refundable to payer
            _releaseUncommitted(contentHash, e); // payer-squat takeover after expiry
        }
        bool renewal = e.payer != address(0);
        if (e.payer == address(0)) {
            if (everCommitted[contentHash]) revert HashAlreadyUsed();
            e.payer = msg.sender; e.bytesStored = bytesStored; e.state = State.Prepaid;
            e.firstPrepaidAt = block.timestamp;
        } else {
            if (e.bytesStored != bytesStored) revert BadAmount(); // one entry, one size truth
            if (!e.committed && block.timestamp > e.firstPrepaidAt + COMMIT_WINDOW) {
                e.firstPrepaidAt = block.timestamp; // fresh reservation; fresh year paid below
            }
        }
        if (lockedGraceSeconds[contentHash] == 0 || (e.paidUntil != 0 && block.timestamp > e.paidUntil)) lockedGraceSeconds[contentHash] = graceSeconds;
        _settle(e, contentHash);
        uint256 beforeBal = usdc.balanceOf(address(this));
        require(usdc.transferFrom(msg.sender, address(this), amount), "USDC");
        uint256 received = usdc.balanceOf(address(this)) - beforeBal;
        if (received < amount) revert BadAmount(); // ruling5: full $0.45/GB/yr must arrive, no fee-token underfund
        e.balance += received; e.vestingAmount += received;
        if (sponsorOf[contentHash] == msg.sender && msg.sender != e.payer) sponsorUnearned[contentHash] += received;
        e.vestingStart = block.timestamp; // reset: new money must not vest from an old start
        uint256 base = e.paidUntil > block.timestamp ? e.paidUntil : block.timestamp;
        e.paidUntil = base + years_ * 365 days;
        e.graceUntil = e.paidUntil + lockedGraceSeconds[contentHash];
        if (e.committed) e.state = State.Active;
        emit Prepaid(contentHash, msg.sender, received, e.paidUntil);
        if (renewal) emit Renewed(contentHash, e.paidUntil);
    }
    /// @notice Manifest-last commit marker: from here, never-delete applies.
    function markCommitted(bytes32 contentHash, bytes32 manifestHash, uint256 bytesStored) external {
        if (msg.sender != attestor) revert NotAttestor(); // owner is not a silent attestor
        Entry storage e = entries[contentHash];
        if (e.payer == address(0)) revert NoEntry();
        if (manifestHash == bytes32(0) || bytesStored != e.bytesStored) revert BadAmount();
        if (e.committed) {
            // Re-commit only a stale commit, same work, fresh locked year prepaid.
            if (block.timestamp <= e.committedAt + MINT_WINDOW) revert AlreadyCommitted();
            if (e.manifestHash != manifestHash) revert HashAlreadyUsed();
            if (e.paidUntil < block.timestamp + 365 days) revert StaleCommit();
            e.committedAt = block.timestamp; e.lockUntil = block.timestamp + 365 days;
        } else {
            if (everCommitted[contentHash]) revert HashAlreadyUsed();
            if (block.timestamp > e.firstPrepaidAt + COMMIT_WINDOW) revert StaleCommit();
            if (e.paidUntil < e.firstPrepaidAt + 365 days) revert BadAmount();
            e.committed = true; everCommitted[contentHash] = true;
            e.manifestHash = manifestHash; e.bytesStored = bytesStored;
            e.committedAt = block.timestamp;
            e.lockUntil = e.firstPrepaidAt + 365 days; // locked year from first prepay
        }
        e.state = State.Active;
        emit Committed(contentHash, manifestHash, bytesStored);
    }
    /// @notice Registry mint gate. Expires with the mint window / paidUntil.
    function mintReady(bytes32 contentHash) public view returns (bool) {
        Entry storage e = entries[contentHash];
        return e.committed && e.paidUntil >= e.lockUntil && block.timestamp < e.paidUntil
            && block.timestamp <= e.committedAt + MINT_WINDOW;
    }
    /// @notice Payer-bound gate: a squatter's entry must not mint for the artist.
    function mintReadyFor(bytes32 contentHash, address payer) external view returns (bool) {
        return entries[contentHash].payer == payer && mintReady(contentHash);
    }
    function mintReadyFor(bytes32 contentHash, address payer, uint8 version) external view returns (bool) { return version == 1 && this.mintReadyFor(contentHash, payer); }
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
        return !entries[contentHash].committed && !everCommitted[contentHash];
    }
    /// @notice Pre-commit refund of UNEARNED prepay only. Earned time is paid
    /// for; committed prepay funds retention and is never refunded/deleted.
    function refundUnused(bytes32 contentHash) external nonReentrant {
        Entry storage e = entries[contentHash];
        if (e.payer != msg.sender) revert NotPayer();
        if (e.committed || everCommitted[contentHash]) revert AlreadyCommitted();
        uint256 amount = _releaseUncommitted(contentHash, e);
        emit Refunded(contentHash, msg.sender, amount);
    }
    /// @notice Withdraw unearned prepay (committed or not). Earned part
    /// stays claimable; paidUntil/grace shrink proportionally and cannot
    /// cut into the locked year. No burn, no forever lock.
    function withdrawUnearned(bytes32 contentHash, uint256 amount) external nonReentrant {
        Entry storage e = entries[contentHash];
        _settle(e, contentHash);
        uint256 su = sponsorUnearned[contentHash];
        bool isSponsor = sponsorOf[contentHash] == msg.sender && su > 0;
        uint256 cap;
        if (msg.sender == e.payer) cap = e.vestingAmount - su;
        else if (isSponsor) cap = su;
        else revert NotPayer();
        if (amount == 0 || amount > cap) revert BadAmount();
        uint256 remaining = e.vestingAmount - amount;
        uint256 g = lockedGraceSeconds[contentHash];
        if (g == 0) g = graceSeconds;
        if (remaining == 0) { if (e.committed && block.timestamp < e.lockUntil) revert BadAmount(); e.paidUntil = block.timestamp; e.graceUntil = block.timestamp + g; }
        else if (e.paidUntil > block.timestamp) {
            e.paidUntil = block.timestamp + ((e.paidUntil - block.timestamp) * remaining) / e.vestingAmount;
            if (e.committed && e.paidUntil < e.lockUntil) revert BadAmount();
            e.graceUntil = e.paidUntil + g;
        }
        e.vestingAmount = remaining;
        e.balance -= amount;
        if (isSponsor) { sponsorUnearned[contentHash] = su - amount; if (su == amount) delete sponsorOf[contentHash]; }
        e.state = e.committed ? (remaining == 0 ? State.Grace : State.Active) : State.Prepaid;
        if (remaining == 0 && !e.committed) _clearReservation(e, contentHash);
        require(usdc.transfer(msg.sender, amount), "USDC");
        emit Withdrawn(contentHash, msg.sender, amount, e.paidUntil);
    }
    /// @notice Earned funds always pay the owner, whoever triggers the claim.
    function claimEarned(bytes32 contentHash) external nonReentrant {
        if (msg.sender != owner && msg.sender != attestor) revert NotAttestor();
        Entry storage e = entries[contentHash]; _settle(e, contentHash);
        uint256 amount = e.claimable; if (amount == 0) revert BadAmount();
        e.claimable = 0; e.balance -= amount;
        require(usdc.transfer(owner, amount), "USDC");
        emit EarnedClaimed(contentHash, owner, amount);
    }
    function attestStored(bytes32 contentHash, uint256 bytesStored, bytes32 manifestHash, uint256 asOf)
        external returns (bool) {
        if (msg.sender != attestor) revert NotAttestor();
        Entry storage e = entries[contentHash];
        if (!e.committed) revert NoEntry();
        if (manifestHash != e.manifestHash || bytesStored != e.bytesStored) revert BadAmount();
        if (asOf == 0 || asOf > block.timestamp || asOf <= _att[contentHash].asOf) revert BadAmount(); // monotonic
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

/// @notice Signed profile metadata (layout 22). Address is identity; name is
/// a claim. A nameHash can be held by one address at a time (first claim,
/// release by holder — D-IDENTITY-NAME); "verified" is a separate verifier
/// attestation and is never implied by holding a name.
contract BavProfileIdentity {
    address public constant CREATOR = 0x118Fc9f45223FF1D2a0D4631E141938b2160BB27;
    struct Profile { bytes32 nameHash; string avatarURI; bytes32 metadataHash;
        uint256 updatedAt; bool verified; }
    address public constant owner = CREATOR; // pinned, no transfer path
    address public verifier;
    address public pendingVerifier;
    mapping(address => Profile) public profiles;
    mapping(bytes32 => address) public nameHolder;
    mapping(address => uint256) public nonces; // replay guard: digest binds current nonce, setProfile increments
    event ProfileSet(address indexed who, bytes32 indexed nameHash, bytes32 metadataHash);
    event NameReleased(address indexed who, bytes32 indexed nameHash);
    event VerifiedSet(address indexed who, bool verified);
    error NotOwner(); error NameTaken(); error BadSignature(); error StaleProfile(); error NoProfile();
    error ZeroAddr(); error BadDecimals(); error ZeroNameHash(); error BadURI();
    /// Verifier rotation is two-step: proposed verifier must accept, so a
    /// fat-fingered or dead verifier address never silently takes the role.
    function setVerifier(address v) external {
        if (msg.sender != owner) revert NotOwner();
        if (v == address(0)) revert ZeroAddr();
        if (verifier == address(0)) { verifier = v; return; }
        pendingVerifier = v;
    }
    function acceptVerifier() external {
        if (msg.sender != pendingVerifier || pendingVerifier == address(0)) revert NotOwner();
        verifier = msg.sender; pendingVerifier = address(0);
    }
    function profileDigest(address who, bytes32 nameHash, bytes32 metadataHash, uint256 expiry)
        public view returns (bytes32) {
        return keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32",
            keccak256(abi.encode("BAV-PROFILE-v2", who, nameHash, metadataHash,
            block.chainid, address(this), expiry, nonces[who])))); // expiry inclusive; nonce kills replay
    }
    function setProfile(bytes32 nameHash, string calldata avatarURI, bytes32 metadataHash,
        uint256 expiry, bytes calldata sig) external {
        if (block.timestamp > expiry) revert StaleProfile();
        if (nameHash == bytes32(0)) revert ZeroNameHash();
        if (bytes(avatarURI).length > 512) revert BadURI();
        if (sig.length != 65) revert BadSignature();
        bytes32 r; bytes32 s; uint8 v;
        assembly { r := calldataload(sig.offset) s := calldataload(add(sig.offset, 32))
            v := byte(0, calldataload(add(sig.offset, 64))) }
        if (v != 27 && v != 28) revert BadSignature();
        if (uint256(s) > 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0)
            revert BadSignature();
        if (ecrecover(profileDigest(msg.sender, nameHash, metadataHash, expiry), v, r, s) != msg.sender)
            revert BadSignature();
        address holder = nameHolder[nameHash];
        if (holder != address(0) && holder != msg.sender) revert NameTaken();
        bytes32 old = profiles[msg.sender].nameHash;
        if (old != bytes32(0) && old != nameHash && nameHolder[old] == msg.sender) delete nameHolder[old];
        nameHolder[nameHash] = msg.sender;
        // Verified badge is bound to the verified name+metadata: any
        // rename, metadata, or avatar change drops it until re-verified.
        bool keepVerified = profiles[msg.sender].verified
            && old == nameHash && profiles[msg.sender].metadataHash == metadataHash
            && keccak256(bytes(profiles[msg.sender].avatarURI)) == keccak256(bytes(avatarURI));
        nonces[msg.sender]++; // consume signature: same sig can never replay
        profiles[msg.sender] = Profile(nameHash, avatarURI, metadataHash, block.timestamp, keepVerified);
        emit ProfileSet(msg.sender, nameHash, metadataHash);
    }
    function releaseName() external {
        bytes32 old = profiles[msg.sender].nameHash;
        if (old != bytes32(0) && nameHolder[old] == msg.sender) delete nameHolder[old];
        profiles[msg.sender].nameHash = bytes32(0);
        profiles[msg.sender].verified = false; // badge never survives release/rename
        emit NameReleased(msg.sender, old);
    }
    function setVerified(address who, bool verified) external {
        if (msg.sender != verifier && msg.sender != owner) revert NotOwner();
        if (who == address(0)) revert ZeroAddr();
        if (profiles[who].nameHash == bytes32(0)) revert NoProfile(); // no verified ghost
        profiles[who].verified = verified; emit VerifiedSet(who, verified);
    }
}
