#!/usr/bin/env bash
# Runs the API/integration suite against an already-running stack.
# Secrets come from env vars, or from ./secrets files created by
# scripts/generate-secrets.sh. Nothing is hard-coded here.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT/tests"
[ -d node_modules ] || npm ci --no-audit --no-fund

export GATEWAY_URL=${GATEWAY_URL:-http://localhost:8080}
export PRODUCT_DIRECT_URL=${PRODUCT_DIRECT_URL:-http://127.0.0.1:3002}
export ADMIN_EMAIL=${ADMIN_EMAIL:-admin@shop.local}
if [ -z "${REDIS_URL:-}" ] && [ -f "$ROOT/secrets/redis_password.txt" ]; then
  REDIS_URL="redis://:$(cat "$ROOT/secrets/redis_password.txt")@127.0.0.1:6379"
  export REDIS_URL
fi
if [ -z "${DATABASE_BASE_URL:-}" ] && [ -f "$ROOT/secrets/postgres_password.txt" ]; then
  DATABASE_BASE_URL="postgres://app:$(cat "$ROOT/secrets/postgres_password.txt")@127.0.0.1:5432"
  export DATABASE_BASE_URL
fi
if [ -z "${ADMIN_PASSWORD:-}" ] && [ -f "$ROOT/secrets/admin_password.txt" ]; then
  ADMIN_PASSWORD=$(cat "$ROOT/secrets/admin_password.txt")
  export ADMIN_PASSWORD
fi
: "${REDIS_URL:?set REDIS_URL or run scripts/generate-secrets.sh}"
: "${DATABASE_BASE_URL:?set DATABASE_BASE_URL or run scripts/generate-secrets.sh}"
: "${ADMIN_PASSWORD:?set ADMIN_PASSWORD or run scripts/generate-secrets.sh}"

echo "API + integration tests against $GATEWAY_URL"
node --test --test-concurrency=1 e2e.test.js

if node -e "require.resolve('playwright')" 2>/dev/null; then
  echo "Browser (frontend) tests"
  node --test --test-concurrency=1 ui.test.js
else
  echo "skipping browser tests (Playwright not installed)"
fi
