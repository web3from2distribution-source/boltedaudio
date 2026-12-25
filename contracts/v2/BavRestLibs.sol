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
    uint256 expiry; // unix seconds; 0 is never valid at execution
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
        bytes32 h = hashQuote(fresh);
        // expiry is part of the supplied receipt, so hash the supplied form
        QuoteReceipt memory s = supplied;
        if (hashQuote(s) != suppliedHash) revert QuoteMismatch();
        return h;
    }
}

library ValidationLib {
    error BadMediaType();
    error BadContentHash();
    error BadURI();
    error CoverRequired();

    uint256 internal constant MAX_URI_BYTES = 512;

    function endsWith(string calldata s, string memory suffix) internal pure returns (bool) {
        bytes calldata b = bytes(s);
        bytes memory suf = bytes(suffix);
        if (b.length < suf.length) return false;
        for (uint256 i = 0; i < suf.length; i++) {
            if (b[b.length - suf.length + i] != suf[i]) return false;
        }
        return true;
    }
    function startsWith(string calldata s, string memory prefix) internal pure returns (bool) {
        bytes calldata b = bytes(s);
        bytes memory pre = bytes(prefix);
        if (b.length < pre.length) return false;
        for (uint256 i = 0; i < pre.length; i++) if (b[i] != pre[i]) return false;
        return true;
    }
    function _lenOk(string calldata s) private pure returns (bool) {
        uint256 n = bytes(s).length;
        return n > 0 && n <= MAX_URI_BYTES;
    }
    /// @notice Ciphertext URI truth: encrypted container only, never a plain
    /// master. DECISION D-URI-SCHEMES: https:// and ipfs:// accepted here;
    /// adding a scheme is a new library version, not an app-side string.
    function requireCiphertextURI(string calldata uri) internal pure {
        if (!_lenOk(uri)) revert BadURI();
        if (!startsWith(uri, "https://") && !startsWith(uri, "ipfs://")) revert BadURI();
        if (!endsWith(uri, ".boltenc")) revert BadURI();
    }
    function requireCoverURI(string calldata uri) internal pure {
        if (bytes(uri).length == 0) revert CoverRequired();
        if (!_lenOk(uri)) revert BadURI();
        if (endsWith(uri, ".boltenc")) revert BadURI(); // cover is public art, not ciphertext
        if (!startsWith(uri, "https://") && !startsWith(uri, "ipfs://")
            && !startsWith(uri, "data:image/")) revert BadURI();
    }
    function requireTrackTruth(MediaType mt, bytes32 contentHash, string calldata mediaURI,
        string calldata sampleURI, string calldata coverURI) internal pure {
        if (mt == MediaType.None) revert BadMediaType();
        if (contentHash == bytes32(0)) revert BadContentHash();
        requireCiphertextURI(mediaURI);
        if (bytes(sampleURI).length != 0) requireCiphertextURI(sampleURI);
        requireCoverURI(coverURI);
    }
    /// @notice Server-issued binding the key server must match before key
    /// release: artist + content + ciphertext + media type, one hash.
    function bindingHash(address artist, bytes32 contentHash, string calldata mediaURI, MediaType mt)
        internal pure returns (bytes32)
    {
        return keccak256(abi.encode("BAV-TRACK-BINDING-v2", artist, contentHash,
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

/// @notice WOTS proof-of-possession verifier (w=16, 67 chains, Keccak).
/// Separate contract so RegistryV2 stays under EIP-170. Verifies the
/// standing unlock signature recovers to the pkHash being anchored, for
/// this registry/wallet/token/track/chain challenge. Same challenge the
/// key server checks; no second WOTS message is ever signed.
contract BavWotsVerifier {
    function unlockChallenge(address registry, address wallet, uint256 tokenId, uint256 trackId)
        public view returns (bytes32) {
        return keccak256(abi.encodePacked("BAV-UNLOCK-v1", registry, wallet,
            tokenId, trackId, block.chainid));
    }
    function verify(address registry, address wallet, uint256 tokenId, uint256 trackId,
        bytes32 pkHash, bytes calldata sig) external view returns (bool) {
        if (sig.length != 67 * 32) return false;
        bytes32 digest = unlockChallenge(registry, wallet, tokenId, trackId);
        uint256[67] memory d; uint256 checksum = 0;
        for (uint256 i = 0; i < 32; i++) {
            uint8 b = uint8(digest[i]);
            d[2 * i] = b >> 4; d[2 * i + 1] = b & 0x0f;
            checksum += 15 - (b >> 4) + 15 - (b & 0x0f);
        }
        d[64] = (checksum >> 8) & 0x0f; d[65] = (checksum >> 4) & 0x0f; d[66] = checksum & 0x0f;
        bytes memory pk = new bytes(67 * 32);
        for (uint256 j = 0; j < 67; j++) {
            bytes32 v;
            assembly { v := calldataload(add(sig.offset, mul(j, 32))) }
            for (uint256 k = d[j]; k < 15; k++) v = keccak256(abi.encodePacked(v));
            assembly { mstore(add(add(pk, 32), mul(j, 32)), v) }
        }
        return keccak256(pk) == pkHash;
    }
}
