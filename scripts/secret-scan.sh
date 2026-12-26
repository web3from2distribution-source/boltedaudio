#!/usr/bin/env bash
# Ruling 36A: fail if tracked files contain likely secrets.
set -u
cd "$(git rev-parse --show-toplevel)"
fail=0
# Tracked key-material filenames
if git ls-files | grep -E '(^|/)(bolted-key-file|server-key|.*-server-key).*\.json$|\.bolt$|\.boltenc$|\.pem$|(^|/)id_(rsa|ed25519)' ; then
  echo "SECRET SCAN: tracked key-material file(s) above"; fail=1
fi
# High-confidence secret shapes in tracked text (test dummies excluded by path)
hits=$(git grep -nE -e '-----BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY-----|AKIA[0-9A-Z]{16}|ghp_[A-Za-z0-9]{36}|github_pat_[A-Za-z0-9_]{40,}|xox[baprs]-[A-Za-z0-9-]{10,}' -- . ':!package-lock.json' ':!scripts/secret-scan.sh' || true)
if [ -n "$hits" ]; then echo "$hits"; echo "SECRET SCAN: secret-shaped string(s) above"; fail=1; fi
[ "$fail" = 0 ] && echo "secret scan clean"
exit $fail
