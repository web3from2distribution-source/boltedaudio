// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
/// Split 2027-01-01 from BavRestLibs.sol for Remix (page froze on the
/// 1,569-line file). Pure file move: logic, ABI, storage layout and
/// deployed-library compatibility unchanged; bytecode identical except
/// metadata hash / link-slot file paths.

/// @title BavRestLibs — quote-receipt binding + URI/media truth (layout 3, 19)
/// @notice EXTERNAL (public) libraries, deliberately: registry runtime was
/// 24,507B (69B EIP-170 margin). QuoteLib/ValidationLib/BavMoveLib/
/// BavCoreLib are deployed once and DELEGATECALL-linked into the
/// registry (state in one BavState struct, see below), regaining a
/// multi-KB margin. Deploy pack MUST deploy+link all four libraries
/// before the registry and record their addresses; unlinked registry
/// bytecode is undeployable. Size gate: `forge build --sizes` registry
/// margin must stay >500B (asserted in BavLoopholeFixes.t.sol).
/// @notice Correction libraries for the BAV rest package. Public HEAD stated
/// d095112f. NOT deployed, NOT live, no fixed/live claim. Standing per-token
/// WOTS unlock semantics are preserved by callers; nothing here rotates it.

enum MediaType { None, MP3, MP4, WAV }

/// @notice A quote is a receipt, not a hint: every field that changes who
/// gets paid is bound, plus chain, registry, fee version and expiry.
struct QuoteReceipt {
    address registry;
    uint256 chainId;
    address minter;
    uint256 trackId;
    uint256 qty;
    uint256 pricePerCopy;
    uint256 artistAmt;
    uint256 treasuryAmt;
    uint256 total;
    uint256 feeVersion;
    uint256 expectedFirstTokenId;
    uint256 expiry; // unix seconds; 0 is never valid at execution
}


interface IStorageAttestor {
    function attestStored(bytes32 contentHash, uint256 bytesStored, bytes32 manifestHash, uint256 asOf)
        external returns (bool);
    function lastAttestation(bytes32 contentHash)
        external view returns (address attestor, uint256 bytesStored, bytes32 manifestHash, uint256 asOf);
}
interface IRouterRegistry { function registry() external view returns (address); }
/// Residual 4: BavStorageLedger escrow entry point (registry-only).
interface IBavStorageLedger {
    function prepayFor(bytes32 escrowId, address payer, uint256 bytesStored,
        uint256 years_) external returns (uint256 amount);
}

/// Explicit key state: 0=None 1=Anchored 2=PendingKey 3=Revoked.
enum KeyState { None, Anchored, PendingKey, Revoked }
struct BavPin { address seller; uint256 price; bool active; }
struct BavTrack { address artist; uint256 price; bytes32 contentHash; MediaType mediaType;
    string mediaURI; string sampleURI; string coverURI; string tracklistURI; bytes32 sampleHash;
    bytes32 bindingHash; bool attested; bool frozen; bool delisted; bool explicit; bool exists; }
struct BavSlotConsent { uint64 expiry; uint16 maxBps; uint32 qtyLeft; }
/// Living work (rulings 1-4, Mr. Redd 2026-12-26): one ordered part of
/// a work. Parts append in creator order; a part may be replaced (old
/// hash stays in trackByContent + PartReplaced history, never silently
/// deleted); there is no delete. Existing owners hear the newest
/// sequence with no new mint/fee/key line.
struct BavPart { bytes32 contentHash; MediaType mediaType; string mediaURI;
    uint256 durationMinutes; uint256 version; bool explicit; }
struct BavCreate { uint256 price; bytes32 contentHash; MediaType mediaType;
    string mediaURI; string sampleURI; bytes32 sampleHash; string coverURI;
    uint256 durationMinutes; bool explicit; uint256 storageBytes; }
struct BavFees { uint256 mintFee; uint256 sampleFee; uint256 pinFee;
    uint256 sendArtistFee; uint256 sendTreasuryFee; }
interface IBavUsdc {
    function transferFrom(address f, address t, uint256 a) external returns (bool);
    function balanceOf(address a) external view returns (uint256);
    function allowance(address o, address s) external view returns (uint256);
}

/// @notice All registry mappings in one storage struct: the size split.
/// Registry holds `BavState internal S` plus scalars/ABI entry points and
/// DELEGATECALLs the libraries below with S (one storage ref, no stub
/// blow-up). The five libraries live one per file (QuoteLib.sol,
/// ValidationLib.sol, BavMoveLib.sol, BavCoreLib.sol, BavTradeLib.sol;
/// split 2027-01-01 from BavRestLibs.sol). Deploy order: QuoteLib ->
/// ValidationLib -> BavMoveLib -> BavCoreLib -> BavTradeLib ->
/// BavStorageLedger -> registry (residual 4: registry ctor binds ledger);
/// unlinked registry bytecode is undeployable. Size gate: registry
/// runtime margin must stay >500B (`forge build --sizes`, asserted in
/// test-foundry/BavLoopholeFixes.t.sol).
struct BavState {
    BavFees fees;
    mapping(bytes32 => bool) attestationUsed;
    mapping(address => bool) profiles;
    mapping(uint256 => BavTrack) tracks;
    mapping(uint256 => address) ownerOf;
    mapping(uint256 => uint256) tokenTrack;
    mapping(uint256 => uint256) tokenMintPrice; // ruling 12A snapshot
    mapping(uint256 => bytes32) wots;
    mapping(bytes32 => uint256) anchorUsedBy; // one line, one token
    mapping(bytes32 => bool) tomb; // once-standing line never reusable
    mapping(uint256 => bytes32) proposed; // gift line awaiting recipient consent
    mapping(uint256 => KeyState) keyState;
    mapping(uint256 => BavPin) pins;
    mapping(address => mapping(uint256 => bool)) heard;
    mapping(address => uint256) balanceOf;
    mapping(address => uint256[]) ownerTokens;
    mapping(uint256 => uint256) ownerIndex;
    mapping(address => uint256[]) anchoredAny; // entry: any BAV NFT
    mapping(uint256 => uint256) anchoredAnyIndex;
    mapping(bytes32 => uint256[]) pinBucket;
    mapping(uint256 => uint256) pinIndex;
    mapping(address => uint256) tracksCreatedDay;
    mapping(address => uint256) tracksCreatedCount;
    mapping(uint256 => uint256) delistedAt;
    mapping(address => uint256) slotIntentNonce;
    mapping(bytes32 => uint256) trackByContent; // ruling 21A uniqueness
    mapping(uint256 => bytes32) rightsHash; // ruling 21A rights attestation
    mapping(bytes32 => BavSlotConsent) slotConsent; // ruling 19A seller consent
    mapping(uint256 => BavPart[]) parts; // living-work sequence, creator order
    mapping(uint256 => uint256) totalMinutes; // sum of current part durations
    mapping(uint256 => uint256) workVersion; // 1 at creation, +1 per living update
    mapping(uint256 => uint256) trackStorageBytes; // ruling 7A added bytes
    mapping(uint256 => uint256) trackStoragePaid; // ruling 7A USDC moved
    mapping(uint256 => uint256) v1Genesis; // ruling 16A V1 id -> V2 track
    mapping(uint256 => address) pendingCreator; // ruling 19C transfer
    // Governance scalars (size split: lib bodies operate on S).
    address owner; address pendingOwner; uint256 pendingOwnerEta;
    address commissionRouter; address pendingRouter; uint256 routerEta;
    address bindingAttestor; address pendingBindingAttestor;
    uint256 bindingAttestorEta; bool paused; uint256 entryTrackId;
    uint256 nextTokenId; uint256 nextTrackId;
    uint256 wiringDeadline; // audit fix 2: instant first-set window
    mapping(uint256 => uint256) frozenUntil; // audit fix 6: freeze cap
}

/// Move/anchor/index/view bodies. Events/errors mirror registry
/// signatures exactly, so log topics and revert selectors match.
