#!/usr/bin/env bash
# Random credentials for Gravitino, as Kubernetes Secrets in namespace gravitino. Idempotent
# (existing Secrets are kept). Values are never printed.
#   gravitino-db             role gravitino on the PROD Postgres (default/postgres), DBs gravitino + gravitino_iceberg
#   gravitino-storage        MinIO user on the PROD MinIO (default/minio), bucket gravitino-warehouse only
#   gravitino-conf-secrets   the same values as env for the Gravitino server (placeholders in gravitino.conf)
#   gravitino-ui-login       UI login (user admin + password), for the admin to read
#   gravitino-ui-htpasswd    bcrypt hash of that login, read by Traefik basicAuth (ingress.sh)
set -euo pipefail

rand() { openssl rand -hex "${1:-24}"; }
exists() { kubectl -n "$1" get secret "$2" >/dev/null 2>&1; }

if exists gravitino gravitino-db; then
  echo "secret gravitino/gravitino-db exists, keeping it"
else
  kubectl -n gravitino create secret generic gravitino-db \
    --from-literal=username=gravitino --from-literal=password="$(rand)" >/dev/null
  echo "secret gravitino/gravitino-db created"
fi

if exists gravitino gravitino-storage; then
  echo "secret gravitino/gravitino-storage exists, keeping it"
else
  kubectl -n gravitino create secret generic gravitino-storage \
    --from-literal=S3_ACCESS_KEY_ID="gravitino-$(rand 4)" \
    --from-literal=S3_SECRET_ACCESS_KEY="$(rand)" >/dev/null
  echo "secret gravitino/gravitino-storage created"
fi

# The Gravitino server reads these as env vars (chart value envFrom); initScript writes them into
# gravitino.conf at start, so they never appear in the chart's ConfigMap.
if exists gravitino gravitino-conf-secrets; then
  echo "secret gravitino/gravitino-conf-secrets exists, keeping it"
else
  db_pass=$(kubectl -n gravitino get secret gravitino-db -o jsonpath='{.data.password}' | base64 -d)
  ak=$(kubectl -n gravitino get secret gravitino-storage -o jsonpath='{.data.S3_ACCESS_KEY_ID}' | base64 -d)
  sk=$(kubectl -n gravitino get secret gravitino-storage -o jsonpath='{.data.S3_SECRET_ACCESS_KEY}' | base64 -d)
  printf 'GRAVITINO_DB_PASSWORD=%s\nS3_ACCESS_KEY_ID=%s\nS3_SECRET_ACCESS_KEY=%s\n' "$db_pass" "$ak" "$sk" \
    | kubectl -n gravitino create secret generic gravitino-conf-secrets --from-env-file=/dev/stdin >/dev/null
  echo "secret gravitino/gravitino-conf-secrets created"
fi

# Login for the web UIs (Traefik basicAuth). Read the password with:
#   kubectl -n gravitino get secret gravitino-ui-login -o jsonpath='{.data.password}' | base64 -d; echo
# The hash is made by Apache htpasswd in a throwaway pod; the password goes in on stdin, never argv.
if exists gravitino gravitino-ui-login && exists gravitino gravitino-ui-htpasswd; then
  echo "secrets gravitino/gravitino-ui-login, gravitino-ui-htpasswd exist, keeping them"
else
  ui_user=admin
  ui_pass=$(rand 16)
  line=$(printf '%s\n' "$ui_pass" | kubectl -n gravitino run "htpasswd-$(rand 3)" -i --rm --quiet \
    --restart=Never --image=httpd:2.4-alpine \
    --overrides='{"spec":{"automountServiceAccountToken":false}}' \
    -- htpasswd -niB -C 12 "$ui_user" | tr -d '\r' | grep "^${ui_user}:\$2")
  [[ -n "$line" ]] || { echo "htpasswd failed" >&2; exit 1; }
  kubectl -n gravitino delete secret gravitino-ui-login gravitino-ui-htpasswd --ignore-not-found >/dev/null
  printf 'username=%s\npassword=%s\n' "$ui_user" "$ui_pass" \
    | kubectl -n gravitino create secret generic gravitino-ui-login --from-env-file=/dev/stdin >/dev/null
  printf '%s\n' "$line" \
    | kubectl -n gravitino create secret generic gravitino-ui-htpasswd --from-file=users=/dev/stdin >/dev/null
  echo "secrets gravitino/gravitino-ui-login and gravitino-ui-htpasswd created (user: $ui_user)"
fi
