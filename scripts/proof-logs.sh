#!/usr/bin/env bash
# Reproducible proof logs (Exodus residual): run Foundry at the five
# standing seeds + Worker suite, save full logs under
# docs/rebuild/proof-logs/. Exit non-zero if any run fails.
set -u
cd "$(dirname "$0")/.."
export PATH="$HOME/.foundry/bin:$PATH"
mkdir -p docs/rebuild/proof-logs
fail=0
{
  echo "BAV proof logs"
  echo "base commit: $(git rev-parse HEAD 2>/dev/null || echo unknown)"
  echo "source tree (HEAD excl. proof-logs): $(git ls-tree -r HEAD | grep -v 'docs/rebuild/proof-logs/' | git hash-object --stdin)"
  echo "working diff vs HEAD (excl. proof-logs): $(git diff HEAD -- $(git ls-files | grep -v '^docs/rebuild/proof-logs/') | git hash-object --stdin)"
  echo "forge: $(forge --version 2>/dev/null | head -1)"
  echo "node: $(node --version)"
  echo "solc/optimizer/evm: 0.8.24 / 200 / cancun viaIR (foundry.toml)"
} > docs/rebuild/proof-logs/README.txt
for seed in 1 7 42 137 2026; do
  echo "== forge seed $seed =="
  if forge test --fuzz-seed "$seed" > "docs/rebuild/proof-logs/foundry-seed-$seed.log" 2>&1; then
    tail -2 "docs/rebuild/proof-logs/foundry-seed-$seed.log"
  else
    echo "FOUNDRY SEED $seed FAILED"; tail -20 "docs/rebuild/proof-logs/foundry-seed-$seed.log"; fail=1
  fi
done
echo "== worker =="
if node cloudflare/test/worker.test.mjs > docs/rebuild/proof-logs/worker.log 2>&1; then
  tail -2 docs/rebuild/proof-logs/worker.log
else
  echo "WORKER FAILED"; tail -20 docs/rebuild/proof-logs/worker.log; fail=1
fi
exit $fail
