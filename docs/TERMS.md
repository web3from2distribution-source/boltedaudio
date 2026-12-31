# Bolted Audio — Terms of Use (ruling 65A)

Effective on publication with the app. Plain-language summary is in the
app under "How to use" §15; this file is the full text. Using Bolted
Audio (registering, buying, reselling, gifting, sampling, or playing a
work) means accepting these terms.

## 1. What Bolted is
Bolted Audio is a direct-to-fan distribution platform. A work is
registered on-chain (Polygon), its encrypted master/sample are stored
off-chain, and each copy is an NFT. Playback streams inside Bolted
only; no download of the master is offered. Bolted holds none of your
tokens: payments move wallet-to-wallet through the registry contract,
and your wallet reserve (above 0.50 USDC and 3 POL) stays in your
wallet until a fee you authorized is due.

## 2. Uploader liability — you sell only what you own
- By registering a work you state that you own, or are licensed to
  sell, every right needed in the master, sample, cover, title, and
  description, including any featured artists, producers, and samples
  of other recordings.
- **The uploader, not Bolted, is liable** for a work registered
  without those rights, for false descriptions, and for taxes/fees
  arising from their sales. The uploader indemnifies Bolted and its
  operator against claims arising from their uploads and sales.
- Display names are not unique and are not verified (ruling 48C).
  The wallet address is the identity; a name alone proves nothing.

## 3. No admin takedown (ruling 34B)
- A registered track stays up. Bolted has **no admin takedown lever**:
  no platform action removes a registered work or revokes playback of
  a copy a buyer owns, and owned playback is never revoked by pause,
  freeze, or delist (ruling 10A; those stop new commerce only).
- Because there is no takedown, rights disputes are between the
  claimant and the uploader whose wallet registered the work. On-chain
  records (artist wallet, content hash, cover history, prices) are
  permanent and public and identify that uploader.
- Register only work you have the rights to sell: a registration
  cannot be undone by Bolted, by the uploader, or by a claimant.

## 4. Buyer license — play and resale
Buying a copy grants the holder, for as long as they hold that copy:
- a non-exclusive license to stream/play the work inside Bolted;
- the right to resell, gift, or otherwise transfer that copy, with
  the license passing to the next holder (resale/P2P is the
  commission sale; there are no commission campaigns, ruling 41C);
- entry to the platform: holding at least one BAV NFT of any work is
  the platform key.
The license does **not** include downloading, copying, redistributing,
publicly performing, synchronizing, or making derivative works from
the master or sample, and does not transfer any copyright. Streams
carry a per-session watermark trace; recording or re-uploading a
stream breaches these terms. The trace record (watermark id, wallet,
work, time) is kept one year for leak investigation, operator-only;
there is no listening-history product or endpoint. Encrypted masters
are public ciphertext (useless without the server-held key); the
sample may be updated by the creator; every sample, cover, and tracklist change is recorded in permanent public history, and the creator pays the added storage into ledger escrow (existing owners and sample buyers are never charged for updates). A paid sample is a preview license to
listen inside Bolted only. Explicit is a label only (ruling 35B).

## 5. Prices, fees, reserve
- Artist-set price, minimum $0.45 and one penny per current minute,
  no price cap (rulings 46B, living-work 4C). Price changes are
  prospective: existing copies keep the price paid (ruling 12A) and
  are never charged again when a work grows.
- **Living work (rulings 1-4):** the creator may add parts to a
  registered work (appended in creator order) and may replace a part.
  Existing owners gain additions free and hear the newest sequence
  with the same copy and key line. A replaced part's hash stays in
  permanent on-chain history; no part can be silently deleted, and
  there is no delete function. Parts play in creator order; shuffle
  and repeat are playback-only and do not reorder the work.
- Platform fees are on top of price and shown as separate lines;
  network gas is separate again and never blended. Receipts show the
  exact breakdown of every amount moved (ruling 49A).
- Keep the wallet reserve above 0.50 USDC and 3 POL; at the exact
  minimum one last app transaction is allowed, then app functions
  lock until top-up. Swapping in MetaMask stays functional; Bolted
  never custodies the reserve.

## 6. Refunds and payment windows (ruling 43A)
- Crypto wallet payments settle instantly and are final: no refund
  (sole exception: an expired uncommitted storage claim taken over by
  another payer credits the unearned storage money to the prior payer
  to withdraw from the storage ledger; committed storage charges,
  escrowed in the ledger at $0.45/GB-year MB-ceil/$0.01-minimum, are
  non-refundable),
  no chargeback, no reversal by Bolted. Verify the artist wallet,
  price, and sample before signing.
- Future Stripe/PayPal/Plaid/card windows hold proceeds in escrow
  until the dispute window closes. A chargeback inside that window
  refunds the buyer from escrow, never from the artist after release.
  No fiat window is live until its provider integration implements
  this escrow rule.

## 7. Taxes — the artist's responsibility
- Artists (and resellers) are responsible for reporting and paying
  tax on their Bolted income in their own jurisdiction. Bolted does
  not withhold tax on crypto sales and is not the seller of the work.
- A future fiat payment provider may be required by law to collect
  tax information or withhold; that provider's terms will say so
  before that window opens.
- Buyers are responsible for any tax on their purchases/resales.

## 8. Permanent records and privacy
On-chain records are permanent and public: wallet addresses,
descriptions, cover history, prices, explicit labels, transfers.
Do not put private information in a description or profile name.
Cover images are re-encoded before upload to strip EXIF/location.

## 9. No warranty; unaudited beta
Bolted is provided as-is. Until an audit is published it is a test
beta: do not use funds you cannot afford to lose. Key files are your
responsibility: a lost key file/passphrase can lock playback of your
copies until you regenerate and re-anchor (ruling 47).

## 10. Changes
Terms changes apply prospectively from publication in the app/repo.
A change never revokes playback of a copy already owned, never
creates a takedown lever over already-registered works, and never
rewrites the price a copy was bought at.
