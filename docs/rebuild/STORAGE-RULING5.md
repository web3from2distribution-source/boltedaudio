# Storage Ruling 5 (concluded) + Rulings 6+ (NOT decided)

Base: original HEAD 23c63da. No clone/gas/deploy/Luna. Commits: b35c20d contract, 3195354 test, fuzz follow-up.

## Ruling 5 — concluded, implemented
Artist prepays 1 year at $0.45/GB/year (pricePerByteYear=9, 20000 micro-USDC units; Ruling 4) at registration, before commit/mint. Holders owe NO per-copy storage contract. Ongoing storage is covered pooled from $0.02 send fees (registry: 20000 micro, split $0.01 artist / $0.01 treasury; artist-as-sender both legs to treasury).

Sequence: prepay(contentHash,bytes,>=1yr) -> markCommitted -> mintReady(contentHash)==true -> only then create/mint in app flow.

Code fixes in BavStorageLedger (contracts/v2/BavStorageAndIdentity.sol), superseding Ruling 3A withdrawal for year 1:
1. Grace-abuse clawback closed: previously artist could commit, immediately withdrawUnearned almost all, shrink paidUntil to ~now, ride 90d grace free, then ExportOnly never-delete. Now committedAt recorded; withdrawUnearned reverts if resulting paidUntil < committedAt+365 days. Excess above locked year remains withdrawable; pre-commit refundUnused unchanged.
2. Stale-prepay commit closed: markCommitted reverts unless paidUntil >= now+365 days (prepay-then-wait no longer commits/mints on a partial year).
3. Under-receipt closed: prepay requires received >= amount (fee-on-transfer token cannot grant a full year for partial payment).
4. mintReady(contentHash) view added as the pre-mint gate: committed && paidUntil >= committedAt+365 days.

Tests (test-foundry/BavFixFirst.t.sol): testStorageWithdrawClaim now asserts mintReady, mid-year clawback reverts, balance unchanged, full 1000 earned/claimable at 365d, stale prepay (warp 2d) cannot markCommitted and !mintReady; testFuzzStorageVesting asserts no clawback at any warp<365d. NOT run locally (no clone per instructions); CI/forge is the proof gate — do not claim green until it runs.

Cover math (pooled, not per-track guarantee): 1 GB-year $0.45 = 45 treasury send-legs ($0.01) or 23 gross sends. Typical 10 MB track = $0.0045/yr, one treasury leg covers ~2.2 years. 100 MB = $0.045/yr = 4.5 legs/yr. Batch send is flat $0.02 for up to 100 copies, so per-copy cover dilutes (see Ruling 9).

Owned play: registry canPlay does not read storage state; pause/freeze/delist never revoke paid play (Ruling 2A). Storage lapse (Grace -> ExportOnly, never-delete, sweepAllowed=false once committed) therefore does not strand holders, but also does not stop platform storage/egress cost (see Rulings 7,10).

## Rulings 6+ — loopholes, NOT decided. Options / effects / recommendation only.

### Ruling 6: Who enforces mintReady before mint?
Fact: registry createTrack/mintCopy do not read BavStorageLedger (no ledger address in registry; ~273B EIP-170 margin at proof HEAD). Gate is currently ledger+app-flow only; a direct registry caller can mint without storage prepay.
Options: A app/worker fail-closed check only (cheap, bypassable on-chain); B registry immutable ledger + check in createTrack (strong, constructor ABI + size risk, redeploy); C attestor-only markCommitted as social gate (status quo trust).
Effects: A/C leave unpaid-mint loophole; B closes it but risks size/ABI churn.
Recommendation: B if size fits after trimming, else A now + B at next registry version. NOT decided.

### Ruling 7: Abandonment after grace (ExportOnly, never-delete)
Fact: after paid year + 90d grace, content is ExportOnly and never deleted; if no sends occur, no $0.02 cover arrives, platform funds storage/egress indefinitely.
Options: A pooled treasury absorbs (simple, unbounded liability); B artist renewal required, delete after notice+export window (bounded, breaks never-delete/owned-play expectation); C cold-archive tier after grace, owners export/restore (bounded cost, slower play); D endowment skim from first-year prepay.
Effects: A socializes abandonment; B/C shift cost/risk to artist/holders.
Recommendation: C + A for owner export, revisit B only with explicit holder notice. NOT decided.

### Ruling 8: Grace cycling / top-up vesting reset
Fact: each lapse gets 90d grace; top-up re-vests remaining+new over extended span (vestingStart resets), which can defer claimable earned amounts.
Options: A grace once per contentHash ever; B grace charged retroactively on renewal; C keep repeat grace; D per-tranche vesting (no reset).
Effects: A/B reduce free-riding, may punish genuine lapses; D is fairest accounting, more code.
Recommendation: B + D. NOT decided.

### Ruling 9: Is $0.02 send cover adequate / earmarked?
Fact: only $0.01 treasury leg is platform money; batch send flat $0.02/100 copies; paused sends may waive fees; no on-chain earmark of treasury leg to storage.
Options: A accounting earmark + solvency dashboard/alerts; B per-copy batch send fee; C raise send fee or storage price; D storage reserve skim from mint/sale fees.
Effects: A transparent but not funded; B/C change user pricing; D diversifies cover.
Recommendation: A immediately, D if pool ratio <2 years of stored GB. NOT decided.

### Ruling 10: Owned play vs storage state / key release
Fact: canPlay ignores Grace/ExportOnly; key-server policy is off-chain. Holders have no per-copy storage contract (Ruling 5), so lapse cannot be billed to them.
Options: A owner keys/play forever, new sales/mints stop at ExportOnly; B owner export-only after grace, streaming stops; C all play stops at ExportOnly (conflicts Ruling 2A collectible standard).
Effects: A protects collectors, platform cost; B bounds egress; C breaks paid-play promise.
Recommendation: A for existing owners, stop new commerce at ExportOnly. NOT decided.

### Ruling 11: bytesStored attestation / payer identity / hash reuse
Fact: prepay bytes are payer-declared; markCommitted bytesStored is attestor-declared; payer need not be track artist; same contentHash cannot re-commit.
Options: A attestor must match manifest/R2 object size, mismatch reverts/slashes; B payer must equal artist; C allow sponsor-payer explicitly; D versioned contentHash for re-uploads.
Effects: A closes under-report (prepay for 1KB, store 1GB); B blocks sponsors/labels; D handles remasters.
Recommendation: A + C + D. NOT decided.

### Ruling 12: Price governance / units / minimums
Fact: owner setPricing can change pricePerByteYear for future prepays; GB = 1e9 bytes in Ruling 4 math (9*1e9/20000=450000 micro=$0.45); tiny files round up to 1 micro, no minimum charge; years are 365d.
Options: A timelock+cap on setPricing; B minimum prepay (e.g. $0.01) per registration; C lock price at registration for renewals; D GiB (2^30) repricing.
Effects: A/C protect artists from hikes; B stops dust/spam registrations; D raises effective price ~7.4%.
Recommendation: A + B, keep GB=1e9 as ruled. NOT decided.
