// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
/// Split 2027-01-01 from BavRestLibs.sol for Remix (page froze on the
/// 1,569-line file). Pure file move: logic, ABI, storage layout and
/// deployed-library compatibility unchanged; bytecode identical except
/// metadata hash / link-slot file paths.
import "./BavTypes.sol";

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
    /// @notice Ciphertext URI truth: encrypted container only, never a plain
    /// master. DECISION D-URI-SCHEMES: https:// and ipfs:// accepted here;
    /// adding a scheme is a new library version, not an app-side string.
    function requireCiphertextURI(string memory uri) public pure {
        if (!_lenOk(uri)) revert BadURI();
        if (!startsWith(uri, "https://") && !startsWith(uri, "ipfs://")) revert BadURI();
        if (!endsWith(uri, ".boltenc")) revert BadURI();
    }
    /// @notice Ruling 31A: uploaded-cover form ONLY. The worker stores a
    /// cover content-addressed as cover/<sha256>.<ext> and serves it at
    /// <base>/cover/<sha256>.<ext>; that exact path form is the only
    /// coverURI createTrack/setCover accept:
    ///   https://<host>/cover/<64 lowercase hex>.<jpg|png|webp>
    /// and nothing after it (no query/fragment/extra segment/trailing
    /// slash). Arbitrary external https, ipfs://, data:, http:, .jpeg,
    /// uppercase hex/ext, and prefix paths (/x/cover/...) all revert.
    /// The host is NOT pinned: the contract cannot know the worker
    /// origin (it may move), so the enforceable truth is scheme + exact
    /// content-addressed path; the name binds the image bytes wherever
    /// the uploaded cover is served from.
    function requireCoverURI(string memory uri) public pure {
        bytes memory b = bytes(uri);
        if (b.length == 0) revert CoverRequired();
        if (!_lenOk(uri) || !startsWith(uri, "https://")) revert BadURI();
        uint256 extLen = 0;
        if (endsWith(uri, ".jpg") || endsWith(uri, ".png")) extLen = 3;
        else if (endsWith(uri, ".webp")) extLen = 4;
        else revert BadURI();
        // Suffix "/cover/" (7) + hex (64) + "." (1) + ext = 72 + extLen.
        uint256 n = b.length;
        if (n < 8 + 1 + 72 + extLen) revert BadURI(); // https:// + host + suffix
        uint256 p = n - (72 + extLen); // index of "/cover/"
        if (b[p] != "/" || b[p + 1] != "c" || b[p + 2] != "o" || b[p + 3] != "v"
            || b[p + 4] != "e" || b[p + 5] != "r" || b[p + 6] != "/"
            || b[p + 71] != ".") revert BadURI();
        for (uint256 i = p + 7; i < p + 71; i++) { // 64 lowercase hex
            bytes1 c = b[i];
            if (!((c >= "0" && c <= "9") || (c >= "a" && c <= "f"))) revert BadURI();
        }
        // Host b[8..p): one authority, no path/query/fragment/userinfo.
        // Labels plus optional :port (digits) only; ends alphanumeric.
        bool port = false;
        for (uint256 i = 8; i < p; i++) {
            bytes1 c = b[i];
            bool digit = c >= "0" && c <= "9";
            bool alnum = digit || (c >= "a" && c <= "z") || (c >= "A" && c <= "Z");
            if (port) { if (!digit) revert BadURI(); }
            else if (c == ":") port = true;
            else if (!alnum && c != "." && c != "-") revert BadURI();
            if ((i == 8 || i == p - 1) && !alnum) revert BadURI();
        }
    }
    /// Ruling 6B tracklist: https/ipfs URI only, bounded length.
    function requireTracklistURI(string calldata uri) public pure {
        if (!_lenOk(uri)) revert BadURI();
        if (!startsWith(uri, "https://") && !startsWith(uri, "ipfs://")) revert BadURI();
    }
    function requireTrackTruth(MediaType mt, bytes32 contentHash, string memory mediaURI,
        string memory sampleURI, string memory coverURI) public pure {
        if (mt == MediaType.None) revert BadMediaType();
        if (contentHash == bytes32(0)) revert BadContentHash();
        requireCiphertextURI(mediaURI);
        requireCiphertextURI(sampleURI); // ruling 45: sample mandatory
        requireCoverURI(coverURI);
    }
    /// @notice Server-issued binding the key server must match before key
    /// release: artist + content + ciphertext + media type, one hash.
    function bindingHash(address artist, bytes32 contentHash, string memory mediaURI, MediaType mt)
        public pure returns (bytes32)
    {
        return keccak256(abi.encode("BAV-TRACK-BINDING-v2", artist, contentHash,
            keccak256(bytes(mediaURI)), uint8(mt)));
    }
}

