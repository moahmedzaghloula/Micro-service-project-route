#!/usr/bin/env bash
# Creates/updates the microshop-secrets Secret from ./secrets files.
# Run scripts/generate-secrets.sh first. Values are never printed.
set -euo pipefail
cd "$(dirname "$0")/.."
for f in postgres_password redis_password jwt_secret internal_token admin_password; do
  [ -s "secrets/$f.txt" ] || { echo "missing secrets/$f.txt - run scripts/generate-secrets.sh"; exit 1; }
done
kubectl create namespace microshop --dry-run=client -o yaml | kubectl apply -f -
kubectl -n microshop create secret generic microshop-secrets \
  --from-file=postgres_password.txt=secrets/postgres_password.txt \
  --from-file=redis_password.txt=secrets/redis_password.txt \
  --from-file=jwt_secret.txt=secrets/jwt_secret.txt \
  --from-file=internal_token.txt=secrets/internal_token.txt \
  --from-file=admin_password.txt=secrets/admin_password.txt \
  --dry-run=client -o yaml | kubectl apply -f -
echo "secret microshop-secrets applied in namespace microshop"
