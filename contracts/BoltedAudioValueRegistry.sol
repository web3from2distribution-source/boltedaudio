// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import "@openzeppelin/contracts/token/ERC721/extensions/ERC721Enumerable.sol";
import "@openzeppelin/contracts/access/Ownable2Step.sol";
import "@openzeppelin/contracts/utils/Pausable.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/utils/Base64.sol";
import "@openzeppelin/contracts/utils/Strings.sol";


/// @title Bolted Audio Value Registry (BAV) v3
/// @notice Bolted Audio is direct-to-fan music distribution with locked
///         NFT content inside the platform — Gumroad, but with music
///         distribution via locked NFT content inside the platform.
///         Artists sell copies directly; buyers own .bolt file NFTs in
///         their own wallet. Lose your phone, keep your music.
///
///         There is NO player NFT and no player/profile fee. This contract
///         simply mints music NFTs for the platform and checks what can
///         play or not. The player is the platform surface; the profile
///         (free, one per wallet, auto-generated on first interaction /
///         wallet login) is the library + player + profile surface.
///
///         Golden rule: if the NFT was not created here, it cannot be
///         opened or played here. Music made here cannot be played
///         elsewhere. canPlay() enforces it: file minted here, owned by
///         the wallet, wallet has its (free) profile, not frozen/paused.
///
///         Fees are calculated ON TOP of the actual transaction cost:
///         network gas is separate, per action, whatever the network
///         requests. Total = artist price + platform fee + network gas;
///         USDC platform split and POL gas are never blended. Quote
///         functions return the platform split; gas is shown per action.
///         Creating NFTs costs $0.01 per copy (100 for $1.00),
///         on top of the artist's copy price. Sending costs $0.02 on
///         top of transaction (gas) fees, split $0.01 treasury / $0.01
///         artist; if the sender IS the artist, the send fee is only
///         $0.01 (treasury cent only). Pin or unpin on the sales page
///         $0.01. Sample $0.01 to the artist, once per wallet per
///         track. Profile creation and track creation are free.
///
///         Bolted Audio is the first music industry release under the
///         DBPrecept Standard. Status: test beta, unaudited, public
///         release January 15, 2027. Minting is not live publicly yet.
///
/// @dev Polygon (137). Only payment types: POL (gas) and native USDC on
///      Polygon (0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359, 6 decimals).
///      Registry holds no USDC. Direct ERC-721 transfers blocked so copies
///      move through registry transfer functions (transfer fee + artist
///      share); sending is owner's decision alone, no permit for NFT sends.
///      Pin/lock semantics: pinForSale locks a copy onto the sales page
///      at a price (buyable via buyPinned); unpinFromSale unlocks/removes
///      it. Each pin/unpin action charges $0.01 USDC to treasury.
///      Chain state is public; production streaming uses encrypted
///      masters (mediaURI points at the encrypted payload; contentHash
///      is the SHA-256 of the plaintext master). Each NFT carries its
///      OWN independent WOTS pattern: tokenWotsPkHash[tokenId] anchors
///      that token's WOTS public-key hash on-chain at mint (or by the
///      current owner re-anchoring after a transfer, which clears the
///      previous owner's pattern). The owner's .bolt key file merely
///      prints/reads the signature line for that pattern — the pattern
///      belongs to the NFT, not the app. Playback requires the line
///      signature to verify against the token's anchored pattern AND
///      ownerOf + canPlay to pass (docs/wots-content-unlock.md). The
///      contract anchors public patterns only, never secrets.
contract BoltedAudioValueRegistry is
    ERC721,
    ERC721Enumerable,
    Ownable2Step,
    Pausable,
    ReentrancyGuard
{
    using SafeERC20 for IERC20;
    using Strings for uint256;
    using Strings for address;

    // --- Money (USDC, 6 decimals) ---------------------------------------
    IERC20 public immutable USDC =
        IERC20(0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359);
    uint256 public constant MINT_FEE_PER_COPY = 10_000; // $0.01 per copy created
    uint256 public constant MIN_BATCH_SIZE = 10;
    uint256 public constant BATCH_SIZE = 100; // max copies per batch mint / batch send
    uint256 public constant PIN_FEE = 10_000; // $0.01 pin or unpin
    uint256 public constant SAMPLE_FEE = 10_000; // $0.01 once per wallet per track, to artist
    uint256 public constant TRANSFER_FEE = 20_000; // $0.02 send fee (on top of gas)
    uint256 public constant ARTIST_SHARE = 10_000; // $0.01
    uint256 public constant TREASURY_SHARE = 10_000; // $0.01
    uint256 public constant MAX_DESCRIPTION_BYTES = 200;
    uint256 public constant MAX_URI_BYTES = 512;

    // Media types. ONLY these three exist: no code can ever be registered.
    uint8 public constant MEDIA_MP3 = 0;
    uint8 public constant MEDIA_MP4 = 1;
    uint8 public constant MEDIA_WAV = 2;

    address public treasury;
    // Commission campaigns router (BoltedCommissionCampaigns), set ONCE
    // by the owner after deployment. The ONLY caller allowed to settle a
    // pinned sale with an affiliate commission carved out of the
    // seller's proceeds (buyPinnedViaCampaign). Set-once: once wired it
    // can never be repointed, so no one — owner included — can redirect
    // seller proceeds later. address(0) = campaigns not wired; plain
    // buyPinned is unaffected either way.
    address private _commissionRouter;

    uint256 public nextTokenId = 1; // 0 means "none"
    uint256 public nextTrackId = 1; // 0 means "none"

    struct Track {
        address artist;
        uint8 mediaType; // 0 = mp3, 1 = mp4, 2 = wav
        bytes32 contentHash; // immutable non-zero SHA-256 of master media
        string description; // 1..200 UTF-8 bytes
        string imageURI; // ipfs:// or https:// cover art, <= 512 bytes ("" = SVG fallback)
        string sampleURI; // ipfs:// or https:// preview audio/video, <= 512 bytes
        string mediaURI; // ipfs:// or https:// (or encrypted payload URL) master, <= 512 bytes
        uint256 price; // artist's own per-copy price, USDC units (0 = free)
        bool exists;
    }

    struct Listing {
        address seller;
        uint256 price;
        bool active; // true = pinned/locked onto the sales page
    }

    struct Profile {
        string name;
        string metadataURI;
        uint256 createdAt;
        bool exists;
    }

    mapping(uint256 => Track) public tracks;
    mapping(uint256 => Listing) public listings;
    mapping(uint256 => uint256) public fileTrack; // file tokenId -> trackId
    mapping(uint256 => bool) public frozen; // file tokenId -> frozen by owner
    mapping(address => Profile) public profiles; // wallet -> free profile (1 per wallet)
    uint256 public profileCount;
    // Token -> that NFT's OWN independent WOTS pattern: the WOTS
    // public-key hash derived for this tokenId (owner content seed +
    // tokenId + trackId + registry + chain; see
    // docs/wots-content-unlock.md), anchored on-chain at mint and
    // re-anchored by each new owner. Any transfer clears it, so a
    // previous owner's signature line no longer matches the anchored
    // pattern. bytes32(0) = no pattern anchored yet (player locked
    // until the owner anchors). Public pattern only — the secret seed
    // never touches the chain. Content keys only, never vault keys.
    mapping(uint256 => bytes32) public tokenWotsPkHash;
    mapping(uint256 => mapping(address => bool)) public hasHeardSample;
    mapping(uint256 => mapping(address => uint256)) public sampleUnlockedAt;

    bool private _internalTransfer; // true only while _move() is running

    // --- Custom errors --------------------------------------------------
    error ZeroAddress();
    error ProfileExists();
    error NoProfile();
    error TrackNotFound(uint256 trackId);
    error TokenNotFound(uint256 tokenId);
    error NotFile(uint256 tokenId);
    error InvalidMediaType(uint8 mediaType);
    error EmptyContentHash();
    error DescriptionEmpty();
    error DescriptionTooLong(uint256 length);
    error URITooLong(uint256 length);
    error InvalidURI();
    error EmptySampleURI();
    error EmptyMediaURI();
    error NotTrackArtist(uint256 trackId, address caller);
    error NotTokenOwner(uint256 tokenId, address caller);
    error NotSeller(uint256 tokenId, address caller);
    error TokenFrozen(uint256 tokenId);
    error DirectTransferBlocked(uint256 tokenId);
    error AlreadyPinned(uint256 tokenId);
    error NotPinned(uint256 tokenId);
    error ZeroPrice();
    error SellerCannotBuy(uint256 tokenId);
    error InvalidBatchSize(uint256 length);
    error BatchTrackMismatch();
    error ZeroWotsPkHash();
    error WotsArrayMismatch();
    error NotCommissionRouter();
    error CommissionTooLarge();

    // --- Events ---------------------------------------------------------
    event ProfileCreated(address indexed wallet);
    event ProfileUpdated(address indexed wallet, string name, string metadataURI);
    event TokenWotsAnchored(uint256 indexed tokenId, address indexed owner, bytes32 wotsPkHash);
    event TokenWotsCleared(uint256 indexed tokenId, address indexed from, address indexed to);
    event TrackCreated(
        uint256 indexed trackId,
        address indexed artist,
        uint8 mediaType,
        uint256 price
    );
    event TrackURIsUpdated(
        uint256 indexed trackId,
        string imageURI,
        string sampleURI,
        string mediaURI
    );
    event FileMinted(
        uint256 indexed trackId,
        uint256 indexed tokenId,
        address indexed buyer,
        uint256 price
    );
    event BatchMinted(
        uint256 indexed trackId,
        address indexed buyer,
        uint256 firstTokenId,
        uint256 count
    );
    event FileTransferred(
        uint256 indexed tokenId,
        address indexed from,
        address indexed to
    );
    event BatchTransferred(
        address indexed from,
        address indexed to,
        uint256 count
    );
    event Pinned(uint256 indexed tokenId, address indexed seller, uint256 price);
    event Unpinned(uint256 indexed tokenId, address indexed seller);
    event Sold(
        uint256 indexed tokenId,
        address indexed seller,
        address indexed buyer,
        uint256 price
    );
    event SampleHeard(
        uint256 indexed trackId,
        address indexed listener,
        address indexed artist
    );
    event FileFrozen(uint256 indexed tokenId);
    event FileUnfrozen(uint256 indexed tokenId);
    /// @notice Fee transparency (Stork Wallet gas-amount strategy): every
    ///         fee-bearing action emits exactly where every cent went.
    ///         artistAmount + sellerAmount + treasuryAmount == total.
    event FeeBreakdown(
        address indexed payer,
        bytes32 indexed action, // "mint","batchMint","transfer","batchTransfer","pin","unpin","buyPinned","sample"
        uint256 indexed refId, // trackId or tokenId
        uint256 artistAmount,
        uint256 sellerAmount,
        uint256 treasuryAmount,
        uint256 total
    );
    event TreasuryUpdated(
        address indexed oldTreasury,
        address indexed newTreasury
    );

    constructor(
        address treasury_
    ) ERC721("Bolted Audio Value", "BAV") Ownable(msg.sender) {
        if (treasury_ == address(0)) revert ZeroAddress();
        treasury = treasury_;
        // Ownable (via Ownable2Step) sets owner = deployer.
    }

    // --- Admin ----------------------------------------------------------
    function setTreasury(address newTreasury) external onlyOwner {
        if (newTreasury == address(0)) revert ZeroAddress();
        emit TreasuryUpdated(treasury, newTreasury);
        treasury = newTreasury;
    }

    /// @notice Wire the commission campaigns router. Owner-only and
    ///         SET-ONCE: the first non-zero router is permanent. Deploy
    ///         order: registry -> campaigns(registry) -> setCommissionRouter.
    function setCommissionRouter(address router) external onlyOwner {
        if (router == address(0) || _commissionRouter != address(0))
            revert ZeroAddress();
        _commissionRouter = router;
    }

    /// @notice Pause the registry. Unlike v1's one-way kill switch, v2 can
    ///         be unpaused by the owner (see unpause()).
    function pause() external onlyOwner {
        _pause();
    }

    function unpause() external onlyOwner {
        _unpause();
    }

    function freezeFile(uint256 tokenId) external onlyOwner {
        if (_ownerOf(tokenId) == address(0) || fileTrack[tokenId] == 0)
            revert NotFile(tokenId);
        frozen[tokenId] = true;
        emit FileFrozen(tokenId);
    }

    function unfreezeFile(uint256 tokenId) external onlyOwner {
        if (_ownerOf(tokenId) == address(0) || fileTrack[tokenId] == 0)
            revert NotFile(tokenId);
        frozen[tokenId] = false;
        emit FileUnfrozen(tokenId);
    }

    // --- Soulbound & freeze enforcement ---------------------------------
    /// @notice Single chokepoint: mints pass; real transfers revert if
    ///         frozen or direct ERC-721 (must use registry transfers).
    function _update(
        address to,
        uint256 tokenId,
        address auth
    ) internal override(ERC721, ERC721Enumerable) returns (address) {
        address from = _ownerOf(tokenId);
        if (from != address(0) && to != address(0)) {
            if (frozen[tokenId]) revert TokenFrozen(tokenId);
            if (!_internalTransfer) revert DirectTransferBlocked(tokenId);
        }
        return super._update(to, tokenId, auth);
    }

    function _increaseBalance(address account, uint128 value)
        internal override(ERC721, ERC721Enumerable)
    { super._increaseBalance(account, value); }

    function supportsInterface(bytes4 interfaceId)
        public view override(ERC721, ERC721Enumerable) returns (bool)
    { return super.supportsInterface(interfaceId); }

    /// @notice Internal token move used only by transferFile, transferBatch,
    ///         and buyPinned. Bypasses the direct-transfer block in _update.
    ///         Clears the token's anchored WOTS pattern: the pattern is the
    ///         current owner's, so on any move the previous owner's unlock
    ///         line stops matching the chain immediately. The new owner
    ///         anchors their own pattern for the token (gas only).
    function _move(address to, uint256 tokenId) internal {
        address from = _ownerOf(tokenId);
        if (tokenWotsPkHash[tokenId] != bytes32(0)) {
            tokenWotsPkHash[tokenId] = bytes32(0);
            emit TokenWotsCleared(tokenId, from, to);
        }
        _internalTransfer = true;
        _update(to, tokenId, address(0));
        _internalTransfer = false;
    }

    // --- Metadata (guaranteed non-blank image) --------------------------
    /// @notice Fully on-chain metadata. Every minted token has a valid,
    ///         non-blank "image": the custom cover-art URI when one is set,
    ///         otherwise a clean on-chain SVG. File tokens also carry
    ///         "animation_url" = the track's mediaURI so NFT viewers and web
    ///         players can render the MP3 / MP4 / WAV directly.
    function tokenURI(
        uint256 tokenId
    ) public view override returns (string memory) {
        _requireOwned(tokenId);
        return _fileTokenURI(tokenId);
    }

    function _fileTokenURI(
        uint256 tokenId
    ) internal view returns (string memory) {
        uint256 trackId = fileTrack[tokenId];
        Track storage t = tracks[trackId];
        string memory image = bytes(t.imageURI).length > 0
            ? t.imageURI
            : _fileSVG(tokenId, trackId, t);
        string memory json = string.concat(
            '{"name":"',
            _escapeJson(t.description),
            " #",
            tokenId.toString(),
            '","description":"',
            _escapeJson(t.description),
            '","image":"',
            _escapeJson(image),
            '","animation_url":"',
            _escapeJson(t.mediaURI),
            '","attributes":[{"trait_type":"Role","value":"Media File"},',
            '{"trait_type":"Track ID","value":',
            trackId.toString(),
            '},{"trait_type":"Media Type","value":"',
            _mediaTypeName(t.mediaType),
            '"},{"trait_type":"Content Hash","value":"',
            Strings.toHexString(uint256(t.contentHash)),
            '"},{"trait_type":"Frozen","value":"',
            frozen[tokenId] ? "Yes" : "No",
            '"}]}'
        );
        return
            string.concat(
                "data:application/json;base64,",
                Base64.encode(bytes(json))
            );
    }

    /// @notice On-chain SVG for a BAV.file: the track title, track/edition
    ///         numbers, media format badge, truncated content hash, artist
    ///         address, and a FROZEN indicator when frozen.
    function _fileSVG(
        uint256 tokenId,
        uint256 trackId,
        Track storage t
    ) internal view returns (string memory) {
        string memory svg = string.concat(
            '<svg xmlns="http://www.w3.org/2000/svg" width="600" height="600" viewBox="0 0 600 600">',
            '<rect width="600" height="600" fill="#0a1830"/>',
            '<rect x="20" y="20" width="560" height="560" fill="none" stroke="#b98f42" stroke-width="6"/>',
            '<text x="300" y="110" font-family="sans-serif" font-size="36" font-weight="bold" fill="#b98f42" text-anchor="middle">BAV.FILE</text>',
            '<text x="300" y="190" font-family="sans-serif" font-size="30" fill="#ffffff" text-anchor="middle">',
            _escapeXml(t.description),
            "</text>",
            '<text x="300" y="260" font-family="sans-serif" font-size="26" fill="#ffffff" text-anchor="middle">Track #',
            trackId.toString(),
            " \u00b7 Edition #",
            tokenId.toString(),
            "</text>"
        );
        svg = string.concat(
            svg,
            '<text x="300" y="330" font-family="sans-serif" font-size="26" fill="#ffffff" text-anchor="middle">',
            _mediaTypeName(t.mediaType),
            "</text>",
            '<text x="300" y="390" font-family="sans-serif" font-size="22" fill="#b98f42" text-anchor="middle">',
            _hexPrefix(t.contentHash, 8),
            "</text>",
            '<text x="300" y="450" font-family="sans-serif" font-size="22" fill="#ffffff" text-anchor="middle">',
            t.artist.toHexString(),
            "</text>"
        );
        if (frozen[tokenId]) {
            svg = string.concat(
                svg,
                '<text x="300" y="520" font-family="sans-serif" font-size="30" font-weight="bold" fill="#ff5555" text-anchor="middle">FROZEN</text>'
            );
        }
        svg = string.concat(svg, "</svg>");
        return
            string.concat(
                "data:image/svg+xml;base64,",
                Base64.encode(bytes(svg))
            );
    }

    function _mediaTypeName(uint8 mediaType) internal pure returns (string memory) {
        if (mediaType == MEDIA_MP3) return "MP3";
        if (mediaType == MEDIA_MP4) return "MP4";
        return "WAV";
    }

    /// @notice "0x" plus the first `nChars` hex digits of a hash, e.g. "0xab12cd34".
    function _hexPrefix(bytes32 h, uint256 nChars) internal pure returns (string memory) {
        return _slice(Strings.toHexString(uint256(h)), 2 + nChars);
    }

    /// @notice First `len` bytes of a string (len must be <= the string length).
    function _slice(string memory s, uint256 len) internal pure returns (string memory) {
        bytes memory b = bytes(s);
        require(len <= b.length, "slice out of range");
        bytes memory out = new bytes(len);
        for (uint256 i = 0; i < len; i++) out[i] = b[i];
        return string(out);
    }

    /// @notice Escape `"`, `\`, and control characters so a description can
    ///         never break JSON parsing in MetaMask, PolygonScan, or OpenSea.
    function _escapeJson(string memory s) internal pure returns (string memory) {
        bytes memory b = bytes(s);
        uint256 extra = 0;
        for (uint256 i = 0; i < b.length; i++) {
            bytes1 c = b[i];
            if (c == 0x22 || c == 0x5c) extra += 1;
            else if (c < 0x20) extra += 5;
        }
        if (extra == 0) return s;
        bytes memory out = new bytes(b.length + extra);
        bytes memory hexDigits = "0123456789abcdef";
        uint256 j = 0;
        for (uint256 i = 0; i < b.length; i++) {
            bytes1 c = b[i];
            if (c == 0x22) {
                out[j++] = 0x5c;
                out[j++] = 0x22;
            } else if (c == 0x5c) {
                out[j++] = 0x5c;
                out[j++] = 0x5c;
            } else if (c < 0x20) {
                out[j++] = 0x5c;
                out[j++] = 0x75; // u
                out[j++] = 0x30; // 0
                out[j++] = 0x30; // 0
                out[j++] = hexDigits[uint8(c) >> 4];
                out[j++] = hexDigits[uint8(c) & 0x0f];
            } else {
                out[j++] = c;
            }
        }
        return string(out);
    }

    /// @notice Escape `& < > " '` so a description can never corrupt an SVG.
    function _escapeXml(string memory s) internal pure returns (string memory) {
        bytes memory b = bytes(s);
        string memory out = "";
        for (uint256 i = 0; i < b.length; i++) {
            bytes1 c = b[i];
            if (c == 0x26) out = string.concat(out, "&amp;");
            else if (c == 0x3c) out = string.concat(out, "&lt;");
            else if (c == 0x3e) out = string.concat(out, "&gt;");
            else if (c == 0x22) out = string.concat(out, "&quot;");
            else if (c == 0x27) out = string.concat(out, "&apos;");
            else out = string.concat(out, string(abi.encodePacked(c)));
        }
        return out;
    }

    // --- URI validation -------------------------------------------------
    /// @notice A URI must be empty (allowed only where the spec says so) or
    ///         an ipfs:// or https:// URL of at most 512 bytes.
    function _checkURI(string memory uri) internal pure {
        bytes memory b = bytes(uri);
        if (b.length == 0) return;
        if (b.length > MAX_URI_BYTES) revert URITooLong(b.length);
        if (!_isValidURI(uri)) revert InvalidURI();
    }

    function _isValidURI(string memory uri) internal pure returns (bool) {
        return
            _startsWith(bytes(uri), bytes("ipfs://")) ||
            _startsWith(bytes(uri), bytes("https://"));
    }

    function _startsWith(
        bytes memory b,
        bytes memory prefix
    ) internal pure returns (bool) {
        if (b.length < prefix.length) return false;
        for (uint256 i = 0; i < prefix.length; i++) {
            if (b[i] != prefix[i]) return false;
        }
        return true;
    }

    // --- Profiles (free, 1 per wallet) ----------------------------------
    /// @notice Create the caller's free profile. Auto-generated on wallet
    ///         login / first interaction (see _ensureProfile); calling this
    ///         explicitly sets name/metadata. One profile per wallet, ever.
    ///         The profile is the library + player + profile surface; the
    ///         library itself is the wallet's owned file NFTs (enumerable
    ///         via balanceOf/tokenOfOwnerByIndex).
    function registerProfile(string calldata displayName, string calldata metadataURI) external whenNotPaused {
        _checkURI(metadataURI);
        Profile storage pr = profiles[msg.sender];
        if (!pr.exists) {
            pr.exists = true; pr.createdAt = block.timestamp; profileCount++;
            emit ProfileCreated(msg.sender);
        }
        pr.name = displayName; pr.metadataURI = metadataURI;
        emit ProfileUpdated(msg.sender, displayName, metadataURI);
    }
    /// @notice Anchor (or re-anchor) a token's OWN independent WOTS
    ///         pattern. Free (gas only). Only the token's current owner
    ///         can anchor its pattern. Used after buyPinned / receive
    ///         (transfers clear the previous owner's pattern), after an
    ///         unanchored mint, and for compromise recovery (fresh seed
    ///         = fresh pattern). The pattern is the WOTS public-key hash
    ///         derived for this tokenId from the owner's content seed
    ///         (docs/wots-content-unlock.md); the secret never goes
    ///         on-chain. Anchoring grants no playback right by itself —
    ///         signature + ownerOf + canPlay still decide at play time.
    function anchorTokenWots(uint256 tokenId, bytes32 wotsPkHash) external whenNotPaused {
        if (fileTrack[tokenId] == 0) revert NotFile(tokenId);
        if (_ownerOf(tokenId) != msg.sender) revert NotTokenOwner(tokenId, msg.sender);
        if (wotsPkHash == bytes32(0)) revert ZeroWotsPkHash();
        _ensureProfile(msg.sender);
        tokenWotsPkHash[tokenId] = wotsPkHash;
        emit TokenWotsAnchored(tokenId, msg.sender, wotsPkHash);
    }
    /// @notice Anchor patterns for up to 100 owned tokens in one call
    ///         (batch mint / batch receive / library sync). Gas only;
    ///         one storage write per token dominates the cost.
    function anchorTokenWotsBatch(uint256[] calldata tokenIds, bytes32[] calldata wotsPkHashes) external whenNotPaused {
        uint256 len = tokenIds.length;
        if (len == 0 || len > BATCH_SIZE) revert InvalidBatchSize(len);
        if (wotsPkHashes.length != len) revert WotsArrayMismatch();
        _ensureProfile(msg.sender);
        for (uint256 i = 0; i < len; i++) {
            uint256 tokenId = tokenIds[i];
            if (fileTrack[tokenId] == 0) revert NotFile(tokenId);
            if (_ownerOf(tokenId) != msg.sender) revert NotTokenOwner(tokenId, msg.sender);
            if (wotsPkHashes[i] == bytes32(0)) revert ZeroWotsPkHash();
            tokenWotsPkHash[tokenId] = wotsPkHashes[i];
            emit TokenWotsAnchored(tokenId, msg.sender, wotsPkHashes[i]);
        }
    }
    function _ensureProfile(address wallet) internal {
        if (!profiles[wallet].exists) {
            profiles[wallet].exists = true;
            profiles[wallet].createdAt = block.timestamp;
            profileCount++;
            emit ProfileCreated(wallet);
        }
    }

    // --- Tracks (the artist's side) -------------------------------------
    /// @notice Register a track. Free to register (lazy minting: the artist
    ///         pays $0 upfront; the fan pays price + fee at purchase).
    ///         mediaType must be 0 (mp3), 1 (mp4), or 2 (wav). description
    ///         is 1..200 bytes. imageURI is optional (empty = on-chain SVG
    ///         fallback); sampleURI and mediaURI are required and must be
    ///         ipfs:// or https:// URLs of at most 512 bytes.
    function createTrack(
        uint8 mediaType,
        bytes32 contentHash,
        string calldata description,
        string calldata imageURI,
        string calldata sampleURI,
        string calldata mediaURI,
        uint256 price
    ) external whenNotPaused returns (uint256 trackId) {
        _ensureProfile(msg.sender);
        if (mediaType > MEDIA_WAV) revert InvalidMediaType(mediaType);
        if (contentHash == bytes32(0)) revert EmptyContentHash();
        if (bytes(description).length == 0) revert DescriptionEmpty();
        if (bytes(description).length > MAX_DESCRIPTION_BYTES)
            revert DescriptionTooLong(bytes(description).length);
        _checkURI(imageURI);
        if (bytes(sampleURI).length == 0) revert EmptySampleURI();
        _checkURI(sampleURI);
        if (bytes(mediaURI).length == 0) revert EmptyMediaURI();
        _checkURI(mediaURI);
        trackId = nextTrackId++;
        tracks[trackId] = Track({
            artist: msg.sender,
            mediaType: mediaType,
            contentHash: contentHash,
            description: description,
            imageURI: imageURI,
            sampleURI: sampleURI,
            mediaURI: mediaURI,
            price: price,
            exists: true
        });
        emit TrackCreated(trackId, msg.sender, mediaType, price);
    }

    /// @notice The track's artist may update the cover art, sample, and
    ///         master media URIs. contentHash and mediaType are immutable.
    ///         Metadata corrections stay available even while paused.
    function updateTrackURIs(
        uint256 trackId,
        string calldata newImageURI,
        string calldata newSampleURI,
        string calldata newMediaURI
    ) external {
        Track storage t = tracks[trackId];
        if (!t.exists) revert TrackNotFound(trackId);
        if (t.artist != msg.sender) revert NotTrackArtist(trackId, msg.sender);
        _checkURI(newImageURI);
        if (bytes(newSampleURI).length == 0) revert EmptySampleURI();
        _checkURI(newSampleURI);
        if (bytes(newMediaURI).length == 0) revert EmptyMediaURI();
        _checkURI(newMediaURI);
        t.imageURI = newImageURI;
        t.sampleURI = newSampleURI;
        t.mediaURI = newMediaURI;
        emit TrackURIsUpdated(trackId, newImageURI, newSampleURI, newMediaURI);
    }

    // --- Buying copies (the fan's side) ---------------------------------
    /// @notice Buy ONE copy of a track. Caller pays the artist's price
    ///         plus the $0.01-per-copy creation fee. Price goes to the
    ///         artist; the $0.01 goes to the treasury (no split at mint).
    ///         This form mints unanchored; anchor the token's WOTS pattern
    ///         with anchorTokenWots before playing. Prefer the pkHash
    ///         form below, which programs the NFT's own pattern at mint.
    function buyCopy(
        uint256 trackId
    ) external nonReentrant whenNotPaused returns (uint256 tokenId) {
        return _buyCopy(trackId, bytes32(0));
    }

    /// @notice Buy ONE copy and anchor the NFT's OWN independent WOTS
    ///         pattern in the same transaction. `wotsPkHash` is the WOTS
    ///         public-key hash derived for the token being minted
    ///         (owner content seed + tokenId + trackId + registry +
    ///         chain). The tokenId is nextTokenId at call time; if another
    ///         mint lands first the pattern is anchored to the actual
    ///         tokenId regardless, and the owner simply re-anchors the
    ///         correctly derived pattern (gas only) — alignment checks
    ///         in the app detect the mismatch. Extra gas vs buyCopy:
    ///         one storage write + event (~25k gas).
    function buyCopy(
        uint256 trackId,
        bytes32 wotsPkHash
    ) external nonReentrant whenNotPaused returns (uint256 tokenId) {
        if (wotsPkHash == bytes32(0)) revert ZeroWotsPkHash();
        return _buyCopy(trackId, wotsPkHash);
    }

    function _buyCopy(uint256 trackId, bytes32 wotsPkHash) internal returns (uint256 tokenId) {
        Track storage t = tracks[trackId];
        if (!t.exists) revert TrackNotFound(trackId);
        _ensureProfile(msg.sender);
        uint256 price = t.price;
        address artist = t.artist;
        if (price > 0) USDC.safeTransferFrom(msg.sender, artist, price);
        USDC.safeTransferFrom(msg.sender, treasury, MINT_FEE_PER_COPY);
        tokenId = nextTokenId++;
        _mint(msg.sender, tokenId);
        fileTrack[tokenId] = trackId;
        if (wotsPkHash != bytes32(0)) {
            tokenWotsPkHash[tokenId] = wotsPkHash;
            emit TokenWotsAnchored(tokenId, msg.sender, wotsPkHash);
        }
        emit FileMinted(trackId, tokenId, msg.sender, price);
        emit FeeBreakdown(msg.sender, "mint", trackId, price, 0, MINT_FEE_PER_COPY, price + MINT_FEE_PER_COPY);
    }

    /// @notice Buy a batch of 10-100 copies. Caller pays quantity x the
    ///         artist's price plus the creation fee of $0.01 per copy
    ///         (100 copies = $1.00). Fee goes to the treasury. This form
    ///         mints unanchored; prefer the pkHashes form below.
    function buyBatch(
        uint256 trackId,
        uint256 quantity
    ) external nonReentrant whenNotPaused returns (uint256 firstTokenId) {
        bytes32[] memory none = new bytes32[](0);
        return _buyBatch(trackId, quantity, none);
    }

    /// @notice Buy a batch of 10-100 copies, anchoring each NFT's OWN
    ///         independent WOTS pattern at mint. `wotsPkHashes[i]` is the
    ///         pattern derived for tokenId firstTokenId + i (firstTokenId
    ///         is nextTokenId at call time; see buyCopy pkHash form for
    ///         the interleaving note and re-anchor remedy). Extra gas vs
    ///         unanchored batch: ~25k per copy (storage write + event),
    ///         so ~2.5M extra gas at 100 copies — still one transaction,
    ///         far cheaper than 100 separate anchor transactions.
    function buyBatch(
        uint256 trackId,
        uint256 quantity,
        bytes32[] calldata wotsPkHashes
    ) external nonReentrant whenNotPaused returns (uint256 firstTokenId) {
        if (wotsPkHashes.length != quantity) revert WotsArrayMismatch();
        return _buyBatch(trackId, quantity, wotsPkHashes);
    }

    function _buyBatch(uint256 trackId, uint256 quantity, bytes32[] memory wotsPkHashes) internal returns (uint256 firstTokenId) {
        if (quantity < MIN_BATCH_SIZE || quantity > BATCH_SIZE)
            revert InvalidBatchSize(quantity);
        Track storage t = tracks[trackId];
        if (!t.exists) revert TrackNotFound(trackId);
        for (uint256 i = 0; i < wotsPkHashes.length; i++)
            if (wotsPkHashes[i] == bytes32(0)) revert ZeroWotsPkHash();
        _ensureProfile(msg.sender);
        uint256 price = t.price;
        address artist = t.artist;
        uint256 totalPrice = price * quantity;
        uint256 fee = MINT_FEE_PER_COPY * quantity;
        if (totalPrice > 0) USDC.safeTransferFrom(msg.sender, artist, totalPrice);
        USDC.safeTransferFrom(msg.sender, treasury, fee);
        firstTokenId = nextTokenId;
        for (uint256 i = 0; i < quantity; i++) {
            uint256 tokenId = nextTokenId++;
            _mint(msg.sender, tokenId);
            fileTrack[tokenId] = trackId;
            if (wotsPkHashes.length != 0) {
                tokenWotsPkHash[tokenId] = wotsPkHashes[i];
                emit TokenWotsAnchored(tokenId, msg.sender, wotsPkHashes[i]);
            }
        }
        emit BatchMinted(trackId, msg.sender, firstTokenId, quantity);
        emit FeeBreakdown(msg.sender, "batchMint", trackId, totalPrice, 0, fee, totalPrice + fee);
    }

    // --- Moving copies --------------------------------------------------
    /// @notice Send ONE file to another wallet (sale, P2P, or gift).
    ///         The SENDER pays $0.02 on top of gas, split $0.01 treasury /
    ///         $0.01 artist; if the sender IS the artist, only $0.01
    ///         (treasury cent only).
    ///         Frozen files cannot be sent. If the
    ///         file was listed, it is unpinned first (no unpin fee on transfer).
    function transferFile(
        uint256 tokenId,
        address to
    ) external nonReentrant whenNotPaused {
        if (_ownerOf(tokenId) != msg.sender)
            revert NotTokenOwner(tokenId, msg.sender);
        if (frozen[tokenId]) revert TokenFrozen(tokenId);
        if (to == address(0)) revert ZeroAddress();
        uint256 trackId = fileTrack[tokenId];
        if (listings[tokenId].active) {
            listings[tokenId].active = false;
            emit Unpinned(tokenId, msg.sender);
        }
        address artist = tracks[trackId].artist;
        _move(to, tokenId);
        (uint256 aAmt, uint256 tAmt) = _collectTransferFee(msg.sender, msg.sender, artist);
        emit FileTransferred(tokenId, msg.sender, to);
        emit FeeBreakdown(msg.sender, "transfer", tokenId, aAmt, 0, tAmt, aAmt + tAmt);
    }

    /// @notice Send a batch of files to another wallet in ONE move, for a
    ///         FLAT $0.02 total on top of gas ($0.01 if sender is the
    ///         artist) — the wholesale / private-deal path. Only
    ///         for batches NOT posted for sale, and only when every file
    ///         comes from the SAME track (so the $0.01 artist share has
    ///         exactly one artist to go to). At most 100 files per call.
    ///         Any pins on moved files are removed first (no unpin fee).
    function transferBatch(
        uint256[] calldata tokenIds,
        address to
    ) external nonReentrant whenNotPaused {
        uint256 len = tokenIds.length;
        if (len == 0 || len > BATCH_SIZE) revert InvalidBatchSize(len);
        if (to == address(0)) revert ZeroAddress();
        uint256 firstTokenId = tokenIds[0];
        if (_ownerOf(firstTokenId) != msg.sender)
            revert NotTokenOwner(firstTokenId, msg.sender);
        if (frozen[firstTokenId]) revert TokenFrozen(firstTokenId);
        uint256 trackId = fileTrack[firstTokenId];
        if (trackId == 0) revert TokenNotFound(firstTokenId);
        for (uint256 i = 1; i < len; i++) {
            uint256 tokenId = tokenIds[i];
            if (_ownerOf(tokenId) != msg.sender)
                revert NotTokenOwner(tokenId, msg.sender);
                if (frozen[tokenId]) revert TokenFrozen(tokenId);
            if (fileTrack[tokenId] != trackId) revert BatchTrackMismatch();
        }
        address artist = tracks[trackId].artist;
        for (uint256 i = 0; i < len; i++) {
            uint256 tokenId = tokenIds[i];
            if (listings[tokenId].active) {
                listings[tokenId].active = false;
                emit Unpinned(tokenId, msg.sender);
            }
            _move(to, tokenId);
        }
        (uint256 aAmt, uint256 tAmt) = _collectTransferFee(msg.sender, msg.sender, artist);
        emit BatchTransferred(msg.sender, to, len);
        emit FeeBreakdown(msg.sender, "batchTransfer", firstTokenId, aAmt, 0, tAmt, aAmt + tAmt);
    }

    // --- Sales page: pin / lock, unpin / unlock -------------------------
    /// @notice Pin/lock a file onto the sales page at `price` (buyable via
    ///         buyPinned). Charges PIN_FEE ($0.01 USDC) to treasury.
    function pinForSale(
        uint256 tokenId,
        uint256 price
    ) external nonReentrant whenNotPaused {
        if (_ownerOf(tokenId) != msg.sender)
            revert NotTokenOwner(tokenId, msg.sender);
        if (frozen[tokenId]) revert TokenFrozen(tokenId);
        if (listings[tokenId].active) revert AlreadyPinned(tokenId);
        if (price == 0) revert ZeroPrice();
        listings[tokenId] = Listing({
            seller: msg.sender,
            price: price,
            active: true
        });
        USDC.safeTransferFrom(msg.sender, treasury, PIN_FEE);
        emit Pinned(tokenId, msg.sender, price);
        emit FeeBreakdown(msg.sender, "pin", tokenId, 0, 0, PIN_FEE, PIN_FEE);
    }

    /// @notice Unpin/unlock a file from the sales page (no longer buyable).
    ///         Charges PIN_FEE ($0.01 USDC) to treasury.
    function unpinFromSale(uint256 tokenId) external nonReentrant whenNotPaused {
        if (!listings[tokenId].active) revert NotPinned(tokenId);
        if (listings[tokenId].seller != msg.sender)
            revert NotSeller(tokenId, msg.sender);
        listings[tokenId].active = false;
        USDC.safeTransferFrom(msg.sender, treasury, PIN_FEE);
        emit Unpinned(tokenId, msg.sender);
        emit FeeBreakdown(msg.sender, "unpin", tokenId, 0, 0, PIN_FEE, PIN_FEE);
    }

    /// @notice Buy a pinned file. Buyer pays the listed price plus the
    ///         send fee on top of gas: $0.02 split $0.01 treasury /
    ///         $0.01 artist, or only $0.01 (treasury cent) when the
    ///         seller IS the artist. Price goes to the seller. (The fee
    ///         rides on the buyer's payment; the seller is the sender.)
    function buyPinned(
        uint256 tokenId
    ) external nonReentrant whenNotPaused {
        _buyPinned(tokenId, msg.sender, address(0), 0);
    }

    /// @notice Buy a pinned file through a commission campaign. ONLY the
    ///         set-once commission router may call this. Settlement is
    ///         identical to buyPinned — buyer pays listed price + send
    ///         fee on top of gas, NFT moves to the buyer, anchored WOTS
    ///         pattern cleared — except `commissionAmount` of the price
    ///         goes to the affiliate instead of the seller. Commission
    ///         comes OUT of seller proceeds: never added on top for the
    ///         buyer, never taken from the artist/treasury fee cents.
    ///         Hard cap: commission can never exceed half the price, so
    ///         even a compromised router cannot divert more than that,
    ///         and only on a real sale the buyer pays for in full.
    ///         Campaign terms (rate, seller consent, affiliate rules)
    ///         are enforced by the router contract, not here.
    function buyPinnedViaCampaign(
        uint256 tokenId,
        address buyer,
        address affiliate,
        uint256 commissionAmount
    ) external nonReentrant whenNotPaused {
        if (msg.sender != _commissionRouter) revert NotCommissionRouter();
        _buyPinned(tokenId, buyer, affiliate, commissionAmount);
    }

    function _buyPinned(
        uint256 tokenId,
        address buyer,
        address affiliate,
        uint256 commissionAmount
    ) internal {
        Listing storage l = listings[tokenId];
        if (!l.active) revert NotPinned(tokenId);
        if (buyer == l.seller) revert SellerCannotBuy(tokenId);
        if (frozen[tokenId]) revert TokenFrozen(tokenId);
        if (_ownerOf(tokenId) != l.seller)
            revert NotTokenOwner(tokenId, l.seller);
        if (commissionAmount * 2 > l.price) revert CommissionTooLarge();
        uint256 trackId = fileTrack[tokenId];
        address artist = tracks[trackId].artist;
        address seller = l.seller;
        uint256 price = l.price;
        l.active = false;
        _move(buyer, tokenId);
        // Seller net = price - commission; affiliate gets the commission.
        // FeeBreakdown sellerAmount stays the GROSS price so the event
        // still sums to the buyer's total; the router emits the exact
        // commission split (CommissionBreakdown) in the same transaction.
        if (price > commissionAmount)
            USDC.safeTransferFrom(buyer, seller, price - commissionAmount);
        if (commissionAmount > 0)
            USDC.safeTransferFrom(buyer, affiliate, commissionAmount);
        (uint256 aAmt, uint256 tAmt) = _collectTransferFee(buyer, seller, artist);
        emit Sold(tokenId, seller, buyer, price);
        emit FeeBreakdown(buyer, "buyPinned", tokenId, aAmt, price, tAmt, price + aAmt + tAmt);
    }

    // --- Samples --------------------------------------------------------
    /// @notice Hear a sample: $0.01 USDC to the artist, charged ONCE per
    ///         wallet per track (already-heard guard: repeat listens are
    ///         free; the artist hears their own sample free). Entitlement
    ///         recorded on-chain; returns sample URI.
    function hearSample(
        uint256 trackId
    ) external nonReentrant whenNotPaused returns (string memory sampleURI) {
        Track storage t = tracks[trackId];
        if (!t.exists) revert TrackNotFound(trackId);
        _ensureProfile(msg.sender);
        if (!hasHeardSample[trackId][msg.sender]) {
            hasHeardSample[trackId][msg.sender] = true;
            sampleUnlockedAt[trackId][msg.sender] = block.timestamp;
            if (msg.sender != t.artist) {
                USDC.safeTransferFrom(msg.sender, t.artist, SAMPLE_FEE);
                emit FeeBreakdown(msg.sender, "sample", trackId, SAMPLE_FEE, 0, 0, SAMPLE_FEE);
            }
            emit SampleHeard(trackId, msg.sender, t.artist);
        }
        sampleURI = t.sampleURI;
    }

    /// @notice Sample playback data for a listener. `unlocked` is true when
    ///         the listener paid the once-only $0.01 sample fee (or heard it) or is the track's artist.
    ///         The sample URI is returned ONLY when unlocked ("" otherwise),
    ///         so front-ends can gate playback on this one call.
    function getSamplePlayback(
        uint256 trackId,
        address listener
    )
        external
        view
        returns (
            bool unlocked,
            uint8 mediaType,
            bytes32 contentHash,
            string memory imageURI,
            string memory sampleURI
        )
    {
        Track storage t = tracks[trackId];
        if (!t.exists) revert TrackNotFound(trackId);
        unlocked = hasHeardSample[trackId][listener] || t.artist == listener;
        mediaType = t.mediaType;
        contentHash = t.contentHash;
        imageURI = t.imageURI;
        sampleURI = unlocked ? t.sampleURI : "";
    }

    // --- The golden rule ------------------------------------------------
    /// @notice THE rule: true ONLY when file was minted here, wallet owns
    ///         it, wallet has its free profile (the player surface), file
    ///         not frozen, contract not paused. Anything not created here
    ///         is not a token here and can never pass.
    function canPlay(uint256 fileId, address wallet) public view returns (bool) {
        if (paused()) return false;
        if (wallet == address(0)) return false;
        if (!profiles[wallet].exists) return false;
        if (fileTrack[fileId] == 0) return false;
        if (frozen[fileId]) return false;
        if (_ownerOf(fileId) != wallet) return false;
        return true;
    }
    /// @notice Playback data; mediaURI only when allowed.
    function getPlaybackData(
        uint256 fileId,
        address wallet
    ) external view returns (
            bool allowed, uint256 trackId, uint8 mediaType, bytes32 contentHash,
            string memory imageURI, string memory mediaURI, string memory description
        ) {
        allowed = canPlay(fileId, wallet);
        trackId = fileTrack[fileId];
        if (trackId != 0) {
            Track storage t = tracks[trackId];
            mediaType = t.mediaType; contentHash = t.contentHash;
            imageURI = t.imageURI; description = t.description;
            mediaURI = allowed ? t.mediaURI : "";
        }
    }

    // --- Fee quotes (show the split before signing) ---------------------
    function quoteMint(uint256 trackId) external view returns (uint256 artistAmount, uint256 treasuryAmount, uint256 total) {
        Track storage t = tracks[trackId];
        if (!t.exists) revert TrackNotFound(trackId);
        return (t.price, MINT_FEE_PER_COPY, t.price + MINT_FEE_PER_COPY);
    }
    function quoteBatchMint(uint256 trackId, uint256 quantity) external view returns (uint256 artistAmount, uint256 treasuryAmount, uint256 total) {
        if (quantity < MIN_BATCH_SIZE || quantity > BATCH_SIZE)
            revert InvalidBatchSize(quantity);
        Track storage t = tracks[trackId];
        if (!t.exists) revert TrackNotFound(trackId);
        uint256 a = t.price * quantity;
        uint256 fee = MINT_FEE_PER_COPY * quantity;
        return (a, fee, a + fee);
    }
    function quoteSample(uint256 trackId, address listener) external view returns (uint256 artistAmount, uint256 total) {
        Track storage t = tracks[trackId];
        if (!t.exists) revert TrackNotFound(trackId);
        if (hasHeardSample[trackId][listener] || listener == t.artist) return (0, 0);
        return (SAMPLE_FEE, SAMPLE_FEE);
    }
    /// @notice Exact send-fee split for `sender`: $0.02 split treasury/
    ///         artist, or $0.01 treasury-only when sender is the artist.
    function quoteTransfer(uint256 tokenId, address sender) external view returns (address artist, uint256 artistAmount, uint256 treasuryAmount, uint256 total) {
        uint256 trackId = fileTrack[tokenId];
        if (trackId == 0) revert TokenNotFound(tokenId);
        artist = tracks[trackId].artist;
        (artistAmount, treasuryAmount) = _transferFeeSplit(sender, artist);
        total = artistAmount + treasuryAmount;
    }
    function quoteBuyPinned(uint256 tokenId) external view returns (address seller, uint256 sellerAmount, uint256 artistAmount, uint256 treasuryAmount, uint256 total) {
        Listing storage l = listings[tokenId];
        if (!l.active) revert NotPinned(tokenId);
        (uint256 aAmt, uint256 tAmt) = _transferFeeSplit(l.seller, tracks[fileTrack[tokenId]].artist);
        return (l.seller, l.price, aAmt, tAmt, l.price + aAmt + tAmt);
    }

    // --- Internals ------------------------------------------------------
    /// @notice Send-fee split: $0.01 treasury + $0.01 artist, except when
    ///         the sender IS the artist — then only the $0.01 treasury
    ///         cent (no paying yourself). On top of gas, always.
    function _transferFeeSplit(address sender, address artist)
        internal pure returns (uint256 artistAmount, uint256 treasuryAmount)
    {
        treasuryAmount = TREASURY_SHARE;
        artistAmount = sender == artist ? 0 : ARTIST_SHARE;
    }
    /// @notice Collect the send fee from `payer` (the sender, or the buyer
    ///         on a pinned sale where the seller is the sender).
    function _collectTransferFee(address payer, address sender, address artist)
        internal returns (uint256 artistAmount, uint256 treasuryAmount)
    {
        (artistAmount, treasuryAmount) = _transferFeeSplit(sender, artist);
        if (artistAmount > 0) USDC.safeTransferFrom(payer, artist, artistAmount);
        USDC.safeTransferFrom(payer, treasury, treasuryAmount);
    }
}
