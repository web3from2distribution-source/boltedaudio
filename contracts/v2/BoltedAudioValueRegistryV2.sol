// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
/// Registry size split part (2027-01-01, Remix freeze): pure file move,
/// logic/ABI/storage/constructor unchanged. Deploy only
/// BoltedAudioValueRegistryV2; every BavRegistry* part is abstract.
import "./BavTypes.sol";
import "./BavMoveLib.sol";
import "./BavCoreLib.sol";
import "./BavTradeLib.sol";
import "./BavRegistryFinalPart1.sol";

contract BoltedAudioValueRegistryV2 is BavRegistryFinalPart1 {
    struct FeeSchedule { uint256 mintFee; uint256 sampleFee; uint256 pinFee;
        uint256 sendArtistFee; uint256 sendTreasuryFee; }
    constructor(address usdc_, address treasury_, address storageLedger_,
        FeeSchedule memory fees_, uint256 minPinPrice_)
        BavRegistryStatePart1(usdc_, treasury_, storageLedger_,
            BavFees(fees_.mintFee, fees_.sampleFee, fees_.pinFee,
                fees_.sendArtistFee, fees_.sendTreasuryFee), minPinPrice_) {}

    function bulkMint(uint256 trackId, uint256 qty, uint256 expectedFirstTokenId,
        uint256 maxTotal, bytes32[] calldata wotsPkHashes) external notPaused nonReentrant {
        if (qty < MIN_BULK || qty > MAX_BATCH) revert BadQty();
        _mint(trackId, qty, expectedFirstTokenId, maxTotal, wotsPkHashes, bytes32(0));
    }
    /// @notice ABI break vs rebuild: expectedTokenId is now required, so a
    /// front-running mint cannot steal the predicted per-token pattern.
    function mintCopy(uint256 trackId, uint256 expectedTokenId, uint256 maxTotal, bytes32 wotsPkHash)
        external notPaused nonReentrant {
        _requireLine(wotsPkHash);
        bytes32[] memory h = new bytes32[](1); h[0] = wotsPkHash;
        _mint(trackId, 1, expectedTokenId, maxTotal, h, bytes32(0));
    }
    function mintWithQuote(QuoteReceipt calldata q, bytes32 quoteHash, bytes32[] calldata wotsPkHashes)
        external notPaused nonReentrant {
        BavCoreLib.verifyMintQuote(S, address(this), FEE_VERSION, S.nextTokenId,
            MIN_BULK, MAX_BATCH, q, quoteHash);
        _mint(q.trackId, q.qty, q.expectedFirstTokenId, q.total, wotsPkHashes, quoteHash);
    }
    function _mint(uint256 trackId, uint256 qty, uint256 expectedFirst, uint256 maxTotal,
        bytes32[] memory hashes, bytes32 quoteHash) internal {
        S.nextTokenId = BavTradeLib.mint(S, usdc, treasury, S.nextTokenId,
            MIN_BULK, MAX_BATCH, trackId, qty, expectedFirst, maxTotal, hashes, quoteHash);
    }

    /// @notice Explicit result codes; artist/repeat are named, never silent.
    function hearSample(uint256 trackId) external notPaused nonReentrant returns (uint8 code) {
        return BavTradeLib.hearSample(S, usdc, trackId);
    }
    function sampleStatus(address who, uint256 trackId) external view returns (uint8) {
        return BavCoreLib.sampleStatus(S, who, trackId);
    }

    // ---- pin / buy (layout 24) ----
    function pinForSale(uint256 tokenId, uint256 price) external notPaused nonReentrant {
        BavTradeLib.pinForSale(S, usdc, treasury, MIN_PIN_PRICE, tokenId, price);
    }
    function unpinFromSale(uint256 tokenId) external { BavCoreLib.unpinFromSale(S, tokenId); }
    function buyPinned(uint256 tokenId, uint256 maxTotal) external notPaused nonReentrant {
        _buyPinned(tokenId, maxTotal, bytes32(0));
    }
    /// @notice Anchored buy: pattern is bound to this exact tokenId in the
    /// same tx, no prediction race (layout 8). Zero hash = explicit error.
    function buyPinnedAndAnchor(uint256 tokenId, uint256 maxTotal, bytes32 wotsPkHash)
        external notPaused nonReentrant {
        _requireLine(wotsPkHash);
        _buyPinned(tokenId, maxTotal, wotsPkHash);
    }
    function _buyPinned(uint256 tokenId, uint256 maxTotal, bytes32 anchor) internal {
        BavTradeLib.buyPinned(S, usdc, treasury, tokenId, maxTotal, anchor);
    }

    // ---- send/gift: exit transfers survive pause/freeze (layout 25) ----
}
