// SPDX-License-Identifier: LicenseRef-Proprietary
pragma solidity 0.8.24;
import "./BavTypes.sol";
// REMIX COMPILE STUB ONLY - signatures/events/errors identical to deployed QuoteLib.
// NEVER deploy this stub. Link the already-deployed QuoteLib address in Remix.
library QuoteLib {
    error QuoteMismatch();
    error StaleQuote();
    function hashQuote(QuoteReceipt memory q) public pure returns (bytes32) { revert("stub"); }
    function verify(QuoteReceipt calldata supplied, QuoteReceipt memory fresh, bytes32 suppliedHash) public view returns (bytes32) { revert("stub"); }
}
