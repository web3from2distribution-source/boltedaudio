# Bolted Audio Terms (Ruling 65, decided)

Status: decided terms for the v2 rebuild. Not legal advice; unaudited software, test beta.

## Ownership and play
- A minted copy is owned by the holding wallet, with permanent play through the platform circuit (.bolt key file + on-chain ownership/canPlay), including storage Grace and ExportOnly.
- Committed media is never deleted by storage expiry. After the paid term: Grace (locked per entry at prepay), then ExportOnly (owners keep play/export; no new sales/mints; sponsor prepay revives to Active).
- Token image is cover art only; master/sample are never token metadata, no animation_url playback path.
- Transfer clears the anchored WOTS pattern; new owner anchors their own.

## Refunds
- No refunds on mint/send/pin/sample/storage once committed/earned, except explicit contract paths returning unearned/uncommitted amounts (payer withdrawUnearned own share, sponsor withdraw of sponsor unearned, refundUnused/release of uncommitted reservations).

## Fees (USDC, gas disclosed separately)
- Mint $0.01/copy platform fee on top of artist price. Send $0.02 on top (artist self-send $0.01). Storage $0.45/GB-year at the entry locked price (quotePrepay shows exact amount).
- Network gas (POL) is separate, estimated/shown before signing, actual + remainder shown after; never blended.

## Taxes
- Creators/sellers pay their own taxes on amounts received; buyers pay taxes applicable to purchases. Platform does not withhold/remit creator taxes under these terms.

## Creator responsibilities
- Own/have rights to masters, samples, cover art. Cover https:// or ipfs:// only (no data:, quotes, backslashes). Masters encrypted before hosting; plaintext never to key server.

## Warnings
- Unaudited; do not use real funds until independent audit. Losing wallet/.bolt file can permanently lose play. Pause/ExportOnly never delete committed media or block profile creation, anchor/revoke recovery, unpin, or export.
