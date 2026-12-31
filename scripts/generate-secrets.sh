#!/usr/bin/env bash
# Generates strong random secrets into ./secrets (git-ignored, mode 600).
# Re-running keeps existing secrets. FORCE=1 rotates them (then you must
# recreate the DB volume, because Postgres/admin keep the old password).
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p secrets
chmod 700 secrets
gen() {
  file="$1"; bytes="$2"
  if [ -s "$file" ] && [ "${FORCE:-}" != "1" ]; then
    echo "keep existing $file"
  else
    umask 077
    openssl rand -hex "$bytes" > "$file"
    chmod 600 "$file"
    echo "created $file"
  fi
}
gen secrets/postgres_password.txt 32
gen secrets/redis_password.txt 32
gen secrets/jwt_secret.txt 48
gen secrets/internal_token.txt 48
gen secrets/admin_password.txt 16
echo "Done. Admin login: admin@shop.local / password in secrets/admin_password.txt"
echo "Never commit or share the secrets/ folder."
