# Commission campaigns and product slots

> **SUPERSEDED — ruling 41C (2026-12-25): no commission campaigns.**
> Resale/P2P is the manual commission sale. App never wires the
> campaigns router; this doc is historical design only. Do not deploy
> or wire campaigns from it.

Gumroad-style affiliate commissions for Bolted Audio, plus multi-copy
product slots. Design intent (Mr. Redd, 2026-12-11): every user can
create commission campaigns for the music NFTs they have for sale, and
sellers can list multiple copies in one product slot — displayed as
"30x copies" — with buyers choosing how many to buy. The two compose:
affiliates promote whole slots and earn commission on every copy sold
through them.

## Architecture — separate contract, minimal registry hook

- **`contracts/BoltedCommissionCampaigns.sol`** (10,578 bytes deployed) — campaigns,
  affiliates, earnings accounting, and atomic product-slot checkout.
  It never holds USDC or NFTs.
- **`contracts/BoltedAudioValueRegistry.sol`** stays the platform law.
  Wrapping `buyPinned` from outside cannot split the price: it pays the
  seller in full and delivers the NFT to its caller, so a wrapper would
  need a second transfer (a second send fee, breaking the settled fee
  schedule) plus a broad seller allowance to claw commission back. So
  the registry gained ONE minimal hook instead:
  - `buyPinnedViaCampaign(tokenId, buyer, affiliate, commissionAmount, maxTotal)`
    — callable only by the commission router; settles exactly like
    `buyPinned(tokenId, maxTotal)` (buyer pays price + send fee on top
    of gas, NFT to buyer, anchored WOTS pattern cleared) except
    `commissionAmount` of the price goes to the affiliate instead of
    the seller. `maxTotal` is the buyer's price guard on this copy's
    total charge, exactly as in a plain pinned buy.
  - `setCommissionRouter(router)` — owner-only and **set-once**, with
    guards: `commissionRouter` is a public getter, a
    `CommissionRouterSet` event is emitted, and the call reverts unless
    the router is a deployed contract (`code.length > 0`) whose
    `registry()` returns this registry — an EOA or a campaigns contract
    wired to a different registry cannot be set. Deploy order:
    registry → campaigns(registry) → `setCommissionRouter`, then read
    `commissionRouter()` back on-chain. Once wired it can never be
    repointed, so no one — owner included — can redirect seller
    proceeds later.
  - Hard cap inside the registry: commission can never exceed half the
    listed price, so even a compromised router cannot divert more than
    that, and only on a real sale the buyer pays for in full.
  - Sizes after the fix pass (solc 0.8.24 pinned, cancun, viaIR,
    optimizer 200): registry **22,366 bytes deployed, 2,210 bytes of
    headroom** under the 24,576 limit; campaigns **10,578 bytes**. The
    headroom was reclaimed by removing the on-chain SVG metadata
    helpers and the unanchored mint forms (mints are anchored-only;
    cover art is required by the app and `tokenURI` never embeds the
    media URI), which paid for the `maxTotal` guards, router
    getter/event/checks, `freezeTrack`, the renounce block, and
    `expectedFirstTokenId`.
  - `FeeBreakdown` on a campaign sale keeps `sellerAmount` = gross
    price, so the event still sums to the buyer's total. The exact
    commission split is emitted by the campaigns contract as
    `CommissionBreakdown` (per copy) and `SlotPurchase` (per checkout)
    in the same transaction.

## Campaigns

- **Create:** any seller — artist or reseller — creates a campaign for a
  track: `createCampaign(trackId, bps, expiry)`. Rate is seller-chosen,
  1–5,000 bps (0.01%–50%). Expiry optional (0 = none). The campaign
  applies to any copy of that track **that seller** has pinned,
  including every copy in a product slot. Creating a campaign for a
  track you don't sell is harmless; it simply never settles.
- **Affiliates pin to their profile (deliberate, on-chain):** join free
  (+ gas) with `joinCampaign(campaignId, minBps)`, setting a personal
  **`minBps` rate floor** (0 = no floor; changeable anytime with
  `updateAffiliateMinBps`, cleared on leave) — a purchase through that
  affiliate reverts (`RateBelowAffiliateMin`) while the campaign rate
  is below the floor, so nobody promotes at one rate and settles at
  another. Then `pinCampaignToProfile(campaignId)`
  pins the campaign's product slot(s) onto the affiliate's own
  profile/storefront — an on-chain pin record (`affiliatePins`), not
  linkshare-only attribution. The pinned commission assets display on
  the affiliate profile alongside their own listings, clearly badged
  as commission items with the rate shown. Purchases from the
  affiliate's profile slot (`buyViaAffiliateProfile` /
  `buySlotViaAffiliateProfile`) attribute commission to that affiliate
  automatically — tracking is the pin record plus the sale events
  (`AffiliatePinnedToProfile`, `CommissionBreakdown`, `SlotPurchase`
  with the affiliate named). Share links still exist
  (`?profile=<wallet>&campaign=<id>`) but are only a door to the
  affiliate profile; link parameters never decide who earns. Unpin
  anytime (`unpinCampaignFromProfile`): later profile sales earn
  nothing and the profile checkout reverts. Leaving a campaign clears
  the pin. Buying direct from the seller pays no commission. The
  seller cannot affiliate (or pin) their own campaign.
- **Sale — pin-required attribution, no exceptions:**
  `buyViaAffiliateProfile(campaignId, tokenId, affiliate, maxTotal)`
  for one copy, or `buySlotViaAffiliateProfile(campaignId, tokenIds,
  affiliate, maxTotal)` for a slot quantity. Both require the
  affiliate's **active profile pin** and respect their `minBps` floor.
  There is no caller-named-affiliate purchase path: attribution is
  always the deliberate pin record. Buyer approves the **registry**
  for the USDC total — exactly as in a plain `buyPinned` — and
  `maxTotal` guards the whole checkout total (all copies, price +
  fees); settlement reverts above it, with no "0 = no guard" mode.
  Settlement is atomic: NFT, price split, and fee split in one
  transaction or not at all. Commission is paid instantly to the
  affiliate wallet; there is nothing to withdraw.
- **Money:** commission = `floor(price × bps / 10000)` per copy, out of
  the seller's proceeds. Seller net = price − commission. Never added
  on top for the buyer; never taken from the artist/treasury fee cents.
  Rounding dust stays with the seller.
- **Anti-abuse:** self-referral blocked (affiliate ≠ buyer), seller
  cannot be their own affiliate, affiliate must have joined **and**
  must currently pin the campaign to their profile, campaign
  must be active and unexpired, listing seller + track must match the
  campaign, and the rate must meet the affiliate's `minBps` floor.
  Deactivation stops future commissions immediately. Rate changes
  apply only going forward — there is no escrow to re-price — and a
  cut below an affiliate's floor stops their sales rather than
  settling them cheaper. Accepted and documented: a buyer using a
  second wallet as their own affiliate can rebate themselves up to the
  seller's chosen rate; the cost falls only on the seller's own
  commission, which is the Gumroad model too.
- **Transparency:** `quoteCampaignBuy` / `quoteSlotBuy` return the exact
  split before signing (price, commission, seller net, artist fee,
  treasury fee, total). Gas is a separate line, shown estimated / on
  hold / actual / remainder by the interface. Earnings are readable
  on-chain: `affiliateEarnings`, `campaignAffiliateEarnings`, and
  per-campaign `sales` / `volume` / `commissionPaid`.

## Product slots — "30x copies"

A slot is **one seller + one track + one price**, with however many
pinned copies sit behind it. Grouping is an app view over registry
listings (no slot state on-chain to go stale); the app shows the live
count as an "Nx copies" badge in marketplace browse and storefronts,
with a quantity selector (1..available).

Direct checkout is `buySlotCopies(tokenIds, maxTotal)` in the
campaigns contract — **no campaign, no affiliate, no commission**,
ever. The affiliate-profile form is
`buySlotViaAffiliateProfile(campaignId, tokenIds, affiliate, maxTotal)`
(pin-required, `minBps`-floored, commission per copy). Both carry the
buyer's `maxTotal` guard on the whole checkout:

- **Atomic quantity purchase:** all copies settle in one transaction or
  none do. If any copy was sold/unpinned/repriced since the page
  loaded, the whole checkout reverts (`ListingMismatch` / `NotPinned`)
  and the buyer re-quotes. Duplicate tokenIds revert the same way.
- **Fees apply per copy**, exactly as in single `buyPinned`: each copy
  costs listed price + send fee ($0.02 split $0.01 treasury / $0.01
  artist, or $0.01 treasury-only when the seller is the artist), on top
  of gas. Five copies = 5 × (price + fee). There is no batch discount
  on sales; the registry's flat batch fee is for person-to-person batch
  **sends**, not purchases. One transaction still saves the buyer the
  repeated signing and base gas of five separate purchases.
- **Commission applies per copy** at the campaign rate when bought
  through a campaign — the expansion mechanic: an affiliate who moves
  a whole 30-copy slot earns on all 30.
- **Partial depletion is normal:** buy 5 of 30 and 25 remain pinned;
  the slot count updates on next load and the slot disappears at zero.
- Quantity cap 100 per checkout (matches the registry batch size).
  Measured gas: `buySlotViaAffiliateProfile` for 100 copies =
  10,195,519 — far under Polygon's block gas limit; batch cost is a
  gas-on-hold display matter, not a safety cap.
- Each bought copy's anchored WOTS pattern is cleared by the registry,
  as in any sale; the app prints unlock lines and anchors the buyer's
  patterns after checkout, as for a single buy.

## Worked example

Slot: 30 copies pinned at $0.50 by a reseller (not the artist).
Campaign at 10%, pinned on an affiliate's profile. Buyer takes 4 copies
from that affiliate's profile slot.

| Line | Per copy | 4 copies |
|---|---|---|
| Listed price | $0.50 | $2.00 |
| Commission to affiliate (from seller) | $0.05 | $0.20 |
| Seller net | $0.45 | $1.80 |
| Send-fee share to artist | $0.01 | $0.04 |
| Send-fee share to treasury | $0.01 | $0.04 |
| **Buyer USDC total** | **$0.52** | **$2.08** |
| Polygon gas | separate line | one transaction |

The buyer pays exactly what four plain `buyPinned` purchases cost.
The affiliate's $0.20 comes out of the seller's $2.00, nowhere else.

## Status and open questions

Test beta, deployment-ready pending final review, not deployed,
unaudited — same as the registry (123/123 Hardhat tests, 37/37
key-server tests; Slither 0 High, 3 benign Medium `unused-return` in
this contract, 13 Low, 7 Info). Deployment needs both addresses
configured in the app (`CONTRACT_ADDRESS`, `CAMPAIGNS_ADDRESS`,
`KEY_SERVER_URL`) and the router wired set-once with the pre-checks in
deploy/V1-LEGACY-DEPLOYMENT-DIRECTIONS-DO-NOT-USE.md.

Settled by Mr. Redd 2026-12-11: any seller may create campaigns;
pinned sales only (not mint sales); sellers set their own prices and
commission rates; affiliates pin on their profile. Rate cap is 50% as
built.

Still open:

1. Campaigns on **mint** sales would need a second registry hook — not
   built; campaigns cover pinned-copy sales and slots.
2. Slot grouping is app-level; an indexer should replace the client
   scan at scale (same known limit as marketplace browse).
