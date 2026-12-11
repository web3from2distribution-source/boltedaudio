# Commission campaigns and product slots

Gumroad-style affiliate commissions for Bolted Audio, plus multi-copy
product slots. Design intent (Mr. Redd, 2026-12-11): every user can
create commission campaigns for the music NFTs they have for sale, and
sellers can list multiple copies in one product slot — displayed as
"30x copies" — with buyers choosing how many to buy. The two compose:
affiliates promote whole slots and earn commission on every copy sold
through them.

## Architecture — separate contract, minimal registry hook

- **`contracts/BoltedCommissionCampaigns.sol`** (7,796 bytes) — campaigns,
  affiliates, earnings accounting, and atomic product-slot checkout.
  It never holds USDC or NFTs.
- **`contracts/BoltedAudioValueRegistry.sol`** stays the platform law.
  Wrapping `buyPinned` from outside cannot split the price: it pays the
  seller in full and delivers the NFT to its caller, so a wrapper would
  need a second transfer (a second send fee, breaking the settled fee
  schedule) plus a broad seller allowance to claw commission back. So
  the registry gained ONE minimal hook instead:
  - `buyPinnedViaCampaign(tokenId, buyer, affiliate, commissionAmount)`
    — callable only by the commission router; settles exactly like
    `buyPinned` (buyer pays price + send fee on top of gas, NFT to
    buyer, anchored WOTS pattern cleared) except `commissionAmount` of
    the price goes to the affiliate instead of the seller.
  - `setCommissionRouter(router)` — owner-only and **set-once**. Deploy
    order: registry → campaigns(registry) → `setCommissionRouter`.
    Once wired it can never be repointed, so no one — owner included —
    can redirect seller proceeds later.
  - Hard cap inside the registry: commission can never exceed half the
    listed price, so even a compromised router cannot divert more than
    that, and only on a real sale the buyer pays for in full.
  - Byte cost: the hook is 774 bytes. The registry had only 431 bytes
    of headroom (24,145 / 24,576), so six redundant view wrappers were
    removed to fit it — `hasProfile`, `getProfile`, `isPinned`,
    `canWalletPlay`, `quotePin`, `wotsPatternOf` — each fully covered
    by a public getter (`profiles()`, `listings()`, `canPlay()`,
    `PIN_FEE()`, `tokenWotsPkHash()` + `ownerOf()`). Registry is now
    **24,524 bytes, 52 bytes of headroom**. Any future registry addition
    requires trimming first (e.g. the unanchored mint forms) — a
    pre-deploy decision, flagged for external review.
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
  (+ gas) with `joinCampaign`, then `pinCampaignToProfile(campaignId)`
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
- **Sale:** `buyViaCampaign(campaignId, tokenId, affiliate)` or slot
  checkout below. Buyer approves the **registry** for the USDC total —
  exactly as in a plain `buyPinned`. Settlement is atomic: NFT, price
  split, and fee split in one transaction or not at all. Commission is
  paid instantly to the affiliate wallet; there is nothing to withdraw.
- **Money:** commission = `floor(price × bps / 10000)` per copy, out of
  the seller's proceeds. Seller net = price − commission. Never added
  on top for the buyer; never taken from the artist/treasury fee cents.
  Rounding dust stays with the seller.
- **Anti-abuse:** self-referral blocked (affiliate ≠ buyer), seller
  cannot be their own affiliate, affiliate must have joined (and, for
  profile checkout, must currently pin the campaign), campaign
  must be active and unexpired, listing seller + track must match the
  campaign. Deactivation stops future commissions immediately. Rate
  changes apply only going forward — there is no escrow to re-price.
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

Checkout is `buySlotCopies(campaignId, tokenIds, affiliate)` in the
campaigns contract — campaignId 0 buys without a campaign:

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

Test beta, not deployed, unaudited — same as the registry. Deployment
needs both addresses configured in the app (`CONTRACT_ADDRESS`,
`CAMPAIGNS_ADDRESS`) and the router wired set-once.

Open for Mr. Redd / external review:

1. Rate cap 50% — right ceiling, or lower/higher?
2. Who can create: any seller (as built), or artist-only for their own
   tracks? As built, resellers can campaign their own listings, which
   is the Gumroad shape.
3. Campaigns on **mint** sales (affiliate earns when fans mint fresh
   copies from the artist) would need a second registry hook — not
   built; campaigns currently cover pinned-copy sales and slots.
4. Registry headroom is 52 bytes after the hook. Trim further before
   deploy (unanchored mint forms are the candidate), or accept?
5. Slot grouping is app-level; an indexer should replace the client
   scan at scale (same known limit as marketplace browse).
