#!/bin/sh
# Reads Docker/Kubernetes secret files and exports what the app expects.
# No secret is ever written in compose, manifests, or the image.
set -eu
if [ -n "${JWT_SECRET_FILE:-}" ]; then
  JWT_SECRET=$(cat "$JWT_SECRET_FILE"); export JWT_SECRET
fi
if [ -n "${INTERNAL_TOKEN_FILE:-}" ]; then
  INTERNAL_TOKEN=$(cat "$INTERNAL_TOKEN_FILE"); export INTERNAL_TOKEN
fi
if [ -n "${ADMIN_PASSWORD_FILE:-}" ]; then
  ADMIN_PASSWORD=$(cat "$ADMIN_PASSWORD_FILE"); export ADMIN_PASSWORD
fi
if [ -n "${DATABASE_PASSWORD_FILE:-}" ]; then
  db_pass=$(cat "$DATABASE_PASSWORD_FILE")
  DATABASE_URL="postgres://${DATABASE_USER:-app}:${db_pass}@${DATABASE_HOST:-postgres}:${DATABASE_PORT:-5432}/${DATABASE_NAME}"
  export DATABASE_URL
fi
if [ -n "${REDIS_PASSWORD_FILE:-}" ]; then
  redis_pass=$(cat "$REDIS_PASSWORD_FILE")
  REDIS_URL="redis://:${redis_pass}@${REDIS_HOST:-redis}:${REDIS_PORT:-6379}"
  export REDIS_URL
fi
if [ "$(id -u)" = "0" ]; then
  exec su-exec node "$@"
fi
exec "$@"
