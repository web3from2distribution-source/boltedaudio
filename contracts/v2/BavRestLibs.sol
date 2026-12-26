// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;

/// @title BavRestLibs — quote-receipt binding + URI/media truth (layout 3, 19)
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
    uint256 expiry; // unix seconds, inclusive: valid at expiry, stale only after it (0 never valid)
}

library QuoteLib {
    error QuoteMismatch();
    error StaleQuote();

    function hashQuote(QuoteReceipt memory q) internal pure returns (bytes32) {
        return keccak256(abi.encode(
            "BAV-QUOTE-v2", q.registry, q.chainId, q.minter, q.trackId, q.qty,
            q.pricePerCopy, q.artistAmt, q.treasuryAmt, q.total, q.feeVersion,
            q.expectedFirstTokenId, q.expiry));
    }

    /// @dev Recompute-and-compare: caller passes the freshly computed quote;
    /// any split substitution with the same total still reverts, because
    /// artistAmt/treasuryAmt/price/feeVersion are compared individually.
    /// @notice Canonical quote math: artist leg is price*qty and total is the sum of legs.
    function validateMath(QuoteReceipt calldata q) internal pure {
        if (q.qty == 0 || q.artistAmt != q.pricePerCopy * q.qty || q.total != q.artistAmt + q.treasuryAmt) revert QuoteMismatch();
    }
    function verify(QuoteReceipt calldata supplied, QuoteReceipt memory fresh, bytes32 suppliedHash)
        internal view returns (bytes32)
    {
        if (supplied.expiry == 0 || block.timestamp > supplied.expiry) revert StaleQuote();
        if (supplied.registry != address(this) || supplied.chainId != block.chainid) revert QuoteMismatch();
        if (supplied.minter != fresh.minter || supplied.trackId != fresh.trackId
            || supplied.qty != fresh.qty || supplied.pricePerCopy != fresh.pricePerCopy
            || supplied.artistAmt != fresh.artistAmt || supplied.treasuryAmt != fresh.treasuryAmt
            || supplied.total != fresh.total || supplied.feeVersion != fresh.feeVersion
            || supplied.expectedFirstTokenId != fresh.expectedFirstTokenId) revert QuoteMismatch();
        validateMath(supplied);
        // expiry is part of the supplied receipt, so hash the supplied form
        QuoteReceipt memory s = supplied;
        if (hashQuote(s) != suppliedHash) revert QuoteMismatch();
        return suppliedHash; // single canonical hash: the supplied receipt, expiry included
    }
}

library ValidationLib {
    error BadMediaType();
    error BadContentHash();
    error BadURI();
    error CoverRequired();

    uint256 internal constant MAX_URI_BYTES = 512;

    function endsWith(string memory s, string memory suffix) internal pure returns (bool) {
        bytes memory b = bytes(s);
        bytes memory suf = bytes(suffix);
        if (b.length < suf.length) return false;
        for (uint256 i = 0; i < suf.length; i++) {
            if (b[b.length - suf.length + i] != suf[i]) return false;
        }
        return true;
    }
    function startsWith(string memory s, string memory prefix) internal pure returns (bool) {
        bytes memory b = bytes(s);
        bytes memory pre = bytes(prefix);
        if (b.length < pre.length) return false;
        for (uint256 i = 0; i < pre.length; i++) if (b[i] != pre[i]) return false;
        return true;
    }
    function _lenOk(string memory s) private pure returns (bool) {
        uint256 n = bytes(s).length;
        return n > 0 && n <= MAX_URI_BYTES;
    }
    function _noBadChars(string memory s) private pure {
        bytes memory b = bytes(s);
        for (uint256 i = 0; i < b.length; i++) {
            bytes1 c = b[i];
            if (c == '"' || c == '\\' || c < 0x20) revert BadURI();
        }
    }
    /// @notice Ciphertext URI truth: encrypted container only, never a plain
    /// master. DECISION D-URI-SCHEMES: https:// and ipfs:// accepted here;
    /// adding a scheme is a new library version, not an app-side string.
    function requireCiphertextURI(string memory uri) internal pure {
        _noBadChars(uri);
        if (!_lenOk(uri)) revert BadURI();
        if (!startsWith(uri, "https://") && !startsWith(uri, "ipfs://")) revert BadURI();
        if (!endsWith(uri, ".boltenc")) revert BadURI();
    }
    function requireCoverURI(string memory uri) internal pure {
        if (bytes(uri).length == 0) revert CoverRequired(); if (bytes(uri).length <= 8) revert BadURI(); // 58: scheme alone (https:// or ipfs://) is not a cover
        if (!_lenOk(uri)) revert BadURI();
        _noBadChars(uri);
        if (endsWith(uri, ".boltenc")) revert BadURI();
        if (!startsWith(uri, "https://") && !startsWith(uri, "ipfs://")) revert BadURI();
    }
    function requireTrackTruth(MediaType mt, bytes32 contentHash, string memory mediaURI,
        string memory sampleURI, string memory coverURI) external pure {
        if (mt == MediaType.None) revert BadMediaType();
        if (contentHash == bytes32(0)) revert BadContentHash();
        requireCiphertextURI(mediaURI);
        if (bytes(sampleURI).length != 0) requireCiphertextURI(sampleURI);
        requireCoverURI(coverURI);
    }
    /// @notice Server-issued binding the key server must match before key
    /// release (v3): chainId + registry + artist + content + ciphertext + media type, one hash.
    function bindingHash(uint256 chainId, address registry, address artist, bytes32 contentHash, string memory mediaURI, MediaType mt)
        internal pure returns (bytes32)
    {
        return keccak256(abi.encode("BAV-TRACK-BINDING-v3", chainId, registry, artist, contentHash,
            keccak256(bytes(mediaURI)), uint8(mt)));
    }
}

/// @notice Rate/quota + attestation interfaces (layout 20). Off-chain
/// enforcement is primary (app/server TS); on-chain hooks are the backstop.
interface IRateQuota {
    /// @return allowed false => caller must revert/429 with retryAfterSeconds
    function checkAndConsume(address who, bytes32 action, uint256 cost)
        external returns (bool allowed, uint256 retryAfterSeconds);
    function quotaOf(address who, bytes32 action) external view returns (uint256 limit, uint256 windowSeconds);
}
interface IStorageAttestor {
    function attestStored(bytes32 contentHash, uint256 bytesStored, bytes32 manifestHash, uint256 asOf)
        external returns (bool);
    function lastAttestation(bytes32 contentHash)
        external view returns (address attestor, uint256 bytesStored, bytes32 manifestHash, uint256 asOf);
}
interface IChargebackEscrow {
    function hold(bytes32 orderId, address payer, address payee, uint256 amount, uint256 releaseAt) external;
    function release(bytes32 orderId) external;
    function clawback(bytes32 orderId, uint256 amount, bytes32 reasonHash) external;
}
