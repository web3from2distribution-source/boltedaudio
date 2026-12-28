import test from 'node:test';
import assert from 'node:assert';
import fs from 'node:fs';
test('decided L1B-L5A legal copy', () => {
  const t = fs.readFileSync(new URL('../docs/LEGAL-TERMS-PRIVACY.md', import.meta.url), 'utf8').toLowerCase();
  for (const s of ['arshad khalil redd','sole proprietor','personally liable','dbprecept.us','governing law and venue are intentionally not chosen','counsel-filtered','every operator power, disclosed','designed pq-safe/recoverable, unaudited','on-device only','explicit consent','must not be retained','must not be put on-chain','minimum data','encrypted','export and delete rights','l6, l7, l8, l9, l10, l11, and l12 remain open']) assert.ok(t.includes(s), s);
});
