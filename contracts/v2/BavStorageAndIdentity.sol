// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
import "./BavRestLibs.sol";

/// @title BavStorageLedger + BavProfileIdentity — layout 5,20,22 corrections
/// @notice Storage: prepaid ledger, grace, never-delete committed media.
/// Identity: signed profile metadata, address-first, verified badge separate
/// from a self-chosen name. NOT deployed/live; policy decisions D-STORAGE-*,
/// D-IDENTITY-* in docs/DECISIONS.md. No secret/key material anywhere here.

interface IERC20S {
    function transferFrom(address f, address t, uint256 a) external returns (bool);
    function transfer(address t, uint256 a) external returns (bool);
    function balanceOf(address a) external view returns (uint256);
    function allowance(address o, address s) external view returns (uint256);
}

/// @notice Mr Redd ruling5 (concluded, supersedes 3A withdrawal): artist prepays 1yr at $0.45/GB/yr at registration before commit/mint (mintReady gate); holders owe NO per-copy storage contract; ongoing storage is pooled from $0.02 send fees. Committed never-delete, refund pre-commit only.
/// committed media can NEVER be deleted by sweep/expiry (sweepAllowed=false
/// forever once committed). Expiry moves Active -> Grace -> ExportOnly:
/// new sales/key-release policy is D-STORAGE-EXPIRY, deletion is not an
/// option in any state. Prepay vests linearly: earned part is claimable
/// by owner/attestor; unearned EXCESS above the locked first prepaid year is withdrawable
/// (paidUntil shrinks to match) — committed money is never locked forever
/// and never silently burned.
contract BavStorageLedger is IStorageAttestor {
    address public constant CREATOR = 0x118Fc9f45223FF1D2a0D4631E141938b2160BB27;
    enum State { None, Prepaid, Active, Grace, ExportOnly }
    struct Entry { address payer; uint256 bytesStored; uint256 balance;
        uint256 paidUntil; uint256 graceUntil; bytes32 manifestHash;
        bool committed; State state;
        uint256 vestingAmount; uint256 vestingStart; uint256 claimable; uint256 committedAt; }
    struct Attestation { address attestor; uint256 bytesStored; bytes32 manifestHash; uint256 asOf; }

    IERC20S public immutable usdc;
    address public constant owner = CREATOR; // pinned, no transfer path
    address public attestor; // storage provider / scrubber signer role
    uint256 public pricePerByteYear; uint256 public constant PRICE_SCALE = 20000; uint256 public constant GB_BYTES = 1_000_000_000; uint256 public constant PRICE_PER_GB_YEAR = 450_000;
    uint256 public graceSeconds;     // D-STORAGE-GRACE, e.g. 90 days
    mapping(bytes32 => Entry) public entries;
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

    error NotOwner(); error ZeroAddr(); error BadAmount(); error NotPayer();
    error AlreadyCommitted(); error NotAttestor(); error Reentrant(); error NoEntry();

    modifier onlyOwner() { if (msg.sender != owner) revert NotOwner(); _; }
    modifier nonReentrant() { if (_lock) revert Reentrant(); _lock = true; _; _lock = false; }

    constructor(address usdc_, uint256 pricePerByteYear_, uint256 graceSeconds_) {
        if (usdc_ == address(0)) revert ZeroAddr();
        if (pricePerByteYear_ == 0 || graceSeconds_ == 0) revert BadAmount();
        usdc = IERC20S(usdc_);
        pricePerByteYear = pricePerByteYear_; graceSeconds = graceSeconds_;
    }
    function setAttestor(address a) external onlyOwner { if (a == address(0)) revert ZeroAddr(); attestor = a; }
    function _settle(Entry storage e) internal {
        if (e.vestingAmount == 0 || e.vestingStart == 0) return;
        if (block.timestamp >= e.paidUntil) {
            e.claimable += e.vestingAmount; e.vestingAmount = 0;
        } else if (block.timestamp > e.vestingStart) {
            uint256 earned = e.vestingAmount - e.vestingAmount
                * (e.paidUntil - block.timestamp) / (e.paidUntil - e.vestingStart);
            e.claimable += earned; e.vestingAmount -= earned;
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

    function quotePrepay(uint256 bytesStored, uint256 years_) public view returns (uint256) {
        uint256 n = bytesStored * pricePerByteYear * years_; return (n + PRICE_SCALE - 1) / PRICE_SCALE; // ruling4 ceil; arg pricePerByteYear=9 exact at 1GB: 450000 micro = $0.45/GB/year
    }
    function prepay(bytes32 contentHash, uint256 bytesStored, uint256 years_) external nonReentrant {
        if (contentHash == bytes32(0) || bytesStored == 0 || years_ == 0) revert BadAmount();
        uint256 amount = quotePrepay(bytesStored, years_);
        Entry storage e = entries[contentHash];
        bool renewal = e.payer != address(0);
        if (e.payer == address(0)) { e.payer = msg.sender; e.bytesStored = bytesStored; e.state = State.Prepaid; }
        else {
            if (e.payer != msg.sender) revert NotPayer(); // no stranger top-up refundable to payer
            if (e.bytesStored != bytesStored) revert BadAmount(); // one entry, one size truth
        }
        _settle(e);
        uint256 beforeBal = usdc.balanceOf(address(this));
        require(usdc.transferFrom(msg.sender, address(this), amount), "USDC");
        uint256 received = usdc.balanceOf(address(this)) - beforeBal;
        if (received < amount) revert BadAmount(); // ruling5: full $0.45/GB/yr must arrive, no fee-token underpay // balance-delta: credit only what arrived
        e.balance += received; e.vestingAmount += received;
        e.vestingStart = block.timestamp; // reset: new money must not vest from an old start
        uint256 base = e.paidUntil > block.timestamp ? e.paidUntil : block.timestamp;
        e.paidUntil = base + years_ * 365 days;
        e.graceUntil = e.paidUntil + graceSeconds;
        if (e.committed) e.state = State.Active;
        emit Prepaid(contentHash, msg.sender, received, e.paidUntil);
        if (renewal) emit Renewed(contentHash, e.paidUntil);
    }
    /// @notice Manifest-last commit marker: from here, never-delete applies.
    function markCommitted(bytes32 contentHash, bytes32 manifestHash, uint256 bytesStored) external {
        if (msg.sender != attestor && msg.sender != owner) revert NotAttestor();
        Entry storage e = entries[contentHash];
        bool renewal = e.payer != address(0);
        if (e.payer == address(0)) revert NoEntry();
        if (e.committed) revert AlreadyCommitted();
        if (manifestHash == bytes32(0) || bytesStored != e.bytesStored) revert BadAmount();
        e.committed = true; e.manifestHash = manifestHash; e.bytesStored = bytesStored;
        if (e.paidUntil < block.timestamp + 365 days) revert BadAmount(); e.committedAt = block.timestamp; e.state = State.Active; // ruling5: artist prepays 1yr at registration, before commit/mint
        emit Committed(contentHash, manifestHash, bytesStored); } function mintReady(bytes32 contentHash) external view returns (bool) { Entry storage e = entries[contentHash]; return e.committed && e.paidUntil >= e.committedAt + 365 days; // ruling5 gate checked before mint; holders owe no per-copy storage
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
        uint256 amount = e.balance;
        delete entries[contentHash]; // no stale fields survive a refund
        if (amount > 0) require(usdc.transfer(msg.sender, amount), "USDC");
        emit Refunded(contentHash, msg.sender, amount);
    }
    /// @notice Withdraw unearned prepay (committed or not). Earned part
    /// stays claimable; paidUntil/grace shrink proportionally. This is
    /// the withdrawal path — no burn, no forever lock.
    function withdrawUnearned(bytes32 contentHash, uint256 amount) external nonReentrant {
        Entry storage e = entries[contentHash];
        if (e.payer != msg.sender) revert NotPayer();
        _settle(e);
        if (amount == 0 || amount > e.vestingAmount) revert BadAmount();
        uint256 remaining = e.vestingAmount - amount;
        uint256 span = e.paidUntil > block.timestamp ? e.paidUntil - block.timestamp : 0;
        uint256 newPaidUntil = remaining == 0 ? block.timestamp
            : block.timestamp + span * remaining / e.vestingAmount; if (e.committed && newPaidUntil < e.committedAt + 365 days) revert BadAmount(); e.paidUntil = newPaidUntil; // ruling5: first prepaid year locked, excess only withdrawable, no grace-abuse clawback
        e.graceUntil = e.paidUntil + graceSeconds;
        e.vestingAmount = remaining; e.balance -= amount; e.vestingStart = block.timestamp;
        if (e.committed) e.state = remaining == 0 ? State.Grace : State.Active;
        require(usdc.transfer(msg.sender, amount), "USDC");
        emit Withdrawn(contentHash, msg.sender, amount, e.paidUntil);
    }
    function claimEarned(bytes32 contentHash) external nonReentrant {
        if (msg.sender != owner && msg.sender != attestor) revert NotAttestor();
        Entry storage e = entries[contentHash]; _settle(e);
        uint256 amount = e.claimable; if (amount == 0) revert BadAmount();
        e.claimable = 0; e.balance -= amount;
        require(usdc.transfer(msg.sender, amount), "USDC");
        emit EarnedClaimed(contentHash, msg.sender, amount);
    }
    function attestStored(bytes32 contentHash, uint256 bytesStored, bytes32 manifestHash, uint256 asOf)
        external returns (bool) {
        if (msg.sender != attestor) revert NotAttestor();
        Entry storage e = entries[contentHash];
        if (!e.committed) revert NoEntry();
        if (manifestHash != e.manifestHash || bytesStored != e.bytesStored) revert BadAmount();
        if (asOf == 0 || asOf > block.timestamp || asOf <= _att[contentHash].asOf) revert BadAmount(); // monotonic: stale attestations rejected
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
    error ZeroAddr(); error ZeroNameHash(); error BadURI();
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
