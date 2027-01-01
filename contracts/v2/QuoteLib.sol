// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.24;
/// Split 2027-01-01 from BavRestLibs.sol for Remix (page froze on the
/// 1,569-line file). Pure file move: logic, ABI, storage layout and
/// deployed-library compatibility unchanged; bytecode identical except
/// metadata hash / link-slot file paths.
import "./BavTypes.sol";

library QuoteLib {
    error QuoteMismatch();
    error StaleQuote();

    function hashQuote(QuoteReceipt memory q) public pure returns (bytes32) {
        return keccak256(abi.encode(
            "BAV-QUOTE-v2", q.registry, q.chainId, q.minter, q.trackId, q.qty,
            q.pricePerCopy, q.artistAmt, q.treasuryAmt, q.total, q.feeVersion,
            q.expectedFirstTokenId, q.expiry));
    }

    /// @dev Recompute-and-compare: caller passes the freshly computed quote;
    /// any split substitution with the same total still reverts, because
    /// artistAmt/treasuryAmt/price/feeVersion are compared individually.
    function verify(QuoteReceipt calldata supplied, QuoteReceipt memory fresh, bytes32 suppliedHash)
        public view returns (bytes32)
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

