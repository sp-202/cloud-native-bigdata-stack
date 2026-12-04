#!/usr/bin/env bash
# Secrets for production Spark (namespaces spark and spark-jobs). Idempotent; values never printed.
#   spark/spark-connect-token        Spark Connect client token (`token=` in the sc:// URL). Kept as is
#                                    once it exists; first copied from the old server's
#                                    default/spark-connect-token so existing clients keep working.
#   spark/spark-connect-tls          TLS cert of spark-connect.<domain> (private CA spark-connect-ca),
#                                    copied from default/spark-connect-tls (same reason).
#   spark{,-jobs}/spark-event-logs-s3  PROD MinIO user limited to bucket spark-event-logs (event logs
#                                    written by every driver, read by the History Server)
#   spark-jobs/spark-dags-s3         PROD MinIO user, READ-ONLY on bucket dags (job scripts)
#   spark-jobs/mssql-db-credentials  copy of default/mssql-db-credentials (SQL Server / NAV, read-only)
# The MinIO users themselves: 02-database/gravitino-minio.sh. UI login: ui-auth/install.sh.
set -euo pipefail

rand() { openssl rand -hex "${1:-24}"; }
exists() { kubectl -n "$1" get secret "$2" >/dev/null 2>&1; }
# copy <from-ns> <name> <to-ns>: data and type only
copy() {
  kubectl -n "$1" get secret "$2" -o json \
    | python3 -c 'import json,sys; s=json.load(sys.stdin); print(json.dumps({"apiVersion":"v1","kind":"Secret","type":s["type"],"metadata":{"name":s["metadata"]["name"],"namespace":sys.argv[1]},"data":s["data"]}))' "$3" \
    | kubectl apply -f - >/dev/null
}

if exists spark spark-connect-token; then
  echo "secret spark/spark-connect-token exists, keeping it"
elif exists default spark-connect-token; then
  copy default spark-connect-token spark; echo "secret spark/spark-connect-token copied from default"
else
  kubectl -n spark create secret generic spark-connect-token --from-literal=token="$(rand 32)" >/dev/null
  echo "secret spark/spark-connect-token created"
fi

if exists spark spark-connect-tls; then
  echo "secret spark/spark-connect-tls exists, keeping it"
elif exists default spark-connect-tls; then
  copy default spark-connect-tls spark; echo "secret spark/spark-connect-tls copied from default"
else
  echo "WARNING: no TLS cert for spark-connect.<domain> (secret default/spark-connect-tls missing)" >&2
fi

if exists spark spark-event-logs-s3; then
  echo "secret spark/spark-event-logs-s3 exists, keeping it"
else
  kubectl -n spark create secret generic spark-event-logs-s3 \
    --from-literal=accessKey="spark-event-logs-$(rand 4)" --from-literal=secretKey="$(rand)" >/dev/null
  echo "secret spark/spark-event-logs-s3 created"
fi
copy spark spark-event-logs-s3 spark-jobs; echo "secret spark-jobs/spark-event-logs-s3 synced from spark"

if exists spark-jobs spark-dags-s3; then
  echo "secret spark-jobs/spark-dags-s3 exists, keeping it"
else
  kubectl -n spark-jobs create secret generic spark-dags-s3 \
    --from-literal=accessKey="spark-dags-ro-$(rand 4)" --from-literal=secretKey="$(rand)" >/dev/null
  echo "secret spark-jobs/spark-dags-s3 created"
fi

copy default mssql-db-credentials spark-jobs
echo "secret spark-jobs/mssql-db-credentials synced from default/mssql-db-credentials"
