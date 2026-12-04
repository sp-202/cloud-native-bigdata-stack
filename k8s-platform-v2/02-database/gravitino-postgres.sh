#!/usr/bin/env bash
# Adds Gravitino's role and databases to the PROD Postgres (default/postgres, 17.12). Additive only:
# no existing role or database is changed. Idempotent (re-run re-syncs the password).
#   role gravitino            password from secret gravitino/gravitino-db
#   DB   gravitino            Gravitino entity store (tables created by the chart's init container)
#   DB   gravitino_iceberg    Iceberg JDBC catalog behind Gravitino's Iceberg REST service
# Runs psql inside the Postgres pod as the local superuser (socket, no password). The role password
# goes in on stdin; Postgres has log_statement=none, so it is not logged. Both DBs are in the nightly
# pg_dumpall backup (CronJob postgres-full-backup).
set -euo pipefail

pw=$(kubectl -n gravitino get secret gravitino-db -o jsonpath='{.data.password}' | base64 -d)
[[ -n "$pw" ]] || { echo "secret gravitino/gravitino-db missing: run 03-apps/gravitino/secrets.sh" >&2; exit 1; }

{
  printf '\\set pw %s\n' "'$pw'"
  cat <<'SQL'
SELECT format('CREATE ROLE gravitino LOGIN PASSWORD %L', :'pw')
  WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'gravitino') \gexec
SELECT format('ALTER ROLE gravitino PASSWORD %L', :'pw') \gexec
SELECT 'CREATE DATABASE gravitino OWNER gravitino'
  WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = 'gravitino') \gexec
SELECT 'CREATE DATABASE gravitino_iceberg OWNER gravitino'
  WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = 'gravitino_iceberg') \gexec
REVOKE ALL ON DATABASE gravitino, gravitino_iceberg FROM PUBLIC;
SQL
} | kubectl -n default exec -i deploy/postgres -- psql -q -U postgres -d postgres -v ON_ERROR_STOP=1 >/dev/null
unset pw
echo "prod postgres: role gravitino, databases gravitino + gravitino_iceberg ready"
