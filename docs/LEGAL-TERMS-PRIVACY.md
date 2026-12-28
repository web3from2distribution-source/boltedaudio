# Legal terms, privacy, and claims — decided L1B–L5A

Status: implemented 2026-12-27. Plain-language product copy, not legal advice. Where older copy conflicts on L1B–L5A, this file controls until counsel-filtered final terms replace it. L6–L12 remain open; L6 is not decided here.

## L1B — Sole proprietor

The operator is Arshad Khalil Redd, a sole proprietor, trading/site: dbprecept.us. No corporation or LLC stands between you and the operator. Plainly, a sole proprietor is personally liable for the business's obligations, subject to applicable law and enforceable limits in final counsel-reviewed terms; "as-is" language does not create a separate entity or eliminate liability the law does not allow to be eliminated. Governing law and venue are intentionally not chosen here: they remain open and counsel-filtered, and no jurisdiction, court, arbitration, or waiver is agreed by this document alone.

## L2B — Every operator power, disclosed

- The operator/server key holder can, with the relevant ciphertext, unwrap a track key and decrypt the master where the design in `docs/AUDIT-LEGAL-PREP.md` so provides; rewrap/rotate server keys; run watermark-trace queries and retain trace records as disclosed (prep docs state 1 year for watermark trace records); and operate the key server (`bav-key-server.mjs`) including refusing service.
- The operator can moderate, suspend, remove, or restrict content/accounts, operate DMCA/legal-process intake, set prospective prices/fees/entry gates/host binding/attestor configuration where code permits, and change website/app/off-chain services prospectively.
- Deployer/factory/registry/fee-recipient and any contract owner/admin/pause/upgrade powers in deployed contracts are unknown until verified in this pass; do not market "no admin", "operator cannot decrypt", or "cannot pause" contrary to the above or before verification.
- RPC, bundler, paymaster, relayer, hosting/CDN, payment-processor, and app-distribution operators can delay, censor, rate-limit, charge back, or refuse service. If a power is later found and not listed, add it here before relying on it.

## L3A — Exact claim

Exact claim: **designed PQ-safe/recoverable, unaudited**. Limits plainly: "designed" is intent, not proof or a guarantee of post-quantum safety or recovery; unaudited means not audited; recovery/access can fail; no "quantum-proof", "guaranteed recovery", or "always recoverable" claim is made.

## L4A — Biometric / State ID

Checks, where offered, are on-device only with explicit consent before use. Raw biometric/State-ID data must not be retained by the operator and must not be put on-chain; only the minimum result/commitment/attestation disclosed at consent may leave the device. A feature that cannot meet this must not be offered under this copy.

## L5A — Data rights

Collect the minimum data needed for the requested feature. Operator-held metadata must be encrypted in transit and at rest where the operator controls storage, access-limited to operating/securing/legal compliance. Users have export and delete rights for operator-held personal data/metadata, subject to legal holds, DMCA/watermark-trace and security records legally required/permitted, and public on-chain data the operator cannot delete. Retention beyond the stated purpose is not authorized.

## Still open

L6, L7, L8, L9, L10, L11, and L12 remain open, including governing law/venue (counsel-filtered), audit, insurance, entity/tax, DMCA agent, accessibility, launch/real funds. Nothing here authorizes contacting/commissioning, spending, deploying, gas, signing, or Tim release.
