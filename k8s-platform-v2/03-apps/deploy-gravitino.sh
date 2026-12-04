#!/usr/bin/env bash
# =============================================================================
# Deploy Apache Gravitino 1.3.1 (lakehouse catalog: Iceberg REST service + web UI), namespace gravitino
# =============================================================================
# - Official chart from apache/gravitino (dev/charts/gravitino), pinned commit. The released OCI chart
#   (apache/gravitino-helm 1.3.11) can't create the schema in an external Postgres; main's can.
# - State in prod, additive only (02-database/gravitino-postgres.sh, gravitino-minio.sh):
#     Postgres default/postgres: role gravitino, DBs gravitino (entity store) + gravitino_iceberg (Iceberg JDBC catalog)
#     MinIO default/minio:       bucket gravitino-warehouse + its own user (STS vending to Spark)
# - UI https://gravitino.<domain> (admin IP + password); Iceberg REST stays in-cluster:
#     http://gravitino.gravitino.svc.cluster.local:9001/iceberg/
# - Spark 4.2.1 test server that uses it: deploy-spark-test.sh
# Idempotent; re-run is safe.
# =============================================================================
set -euo pipefail
cd "$(dirname "$0")"

GRAVITINO_REPO=https://github.com/apache/gravitino.git
GRAVITINO_CHART_COMMIT=6355961686f60889b7b4d452f00c58d7b7e92a08   # main, 2026-12-03

step() { echo; echo "=== $*"; }

step "Namespace, quota"
kubectl apply -f gravitino/namespace.yaml

step "RBAC: service account, network policies"
kubectl apply -f gravitino/rbac.yaml

step "Secrets"
./gravitino/secrets.sh

step "Prod Postgres: role + databases (additive)"
../02-database/gravitino-postgres.sh

step "Prod MinIO: bucket + user (additive)"
kubectl get namespace spark-test >/dev/null 2>&1 && kubectl -n spark-test get secret spark-test-logs-s3 >/dev/null 2>&1 \
  && ../02-database/gravitino-minio.sh \
  || echo "spark-test secrets not there yet: deploy-spark-test.sh runs gravitino-minio.sh"

step "Gravitino (Helm, chart @ ${GRAVITINO_CHART_COMMIT:0:7})"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
git -C "$work" init -q
git -C "$work" remote add origin "$GRAVITINO_REPO"
git -C "$work" config core.sparseCheckout true
echo "dev/charts/" > "$work/.git/info/sparse-checkout"
git -C "$work" fetch -q --depth 1 origin "$GRAVITINO_CHART_COMMIT"
git -C "$work" checkout -q FETCH_HEAD
helm dependency build "$work/dev/charts/gravitino" >/dev/null
# Schema init only on an empty DB (the chart's SQL fails when the tables already exist).
tables=$(kubectl -n default exec deploy/postgres -- psql -U postgres -d gravitino -Atc \
  "select count(*) from information_schema.tables where table_schema='public'")
init=false; [[ "$tables" == 0 ]] && init=true
echo "gravitino DB tables: $tables -> schema init: $init"
helm upgrade --install gravitino "$work/dev/charts/gravitino" \
  -n gravitino -f gravitino/values.yaml --set postgresql.init.enabled=$init --wait --timeout 10m

step "Ingress for the web UI (admin IP + password)"
./gravitino/ingress.sh

step "Metalake, catalog, Spark user + role (Gravitino access control)"
./gravitino/setup-catalog.sh

step "Done"
kubectl -n gravitino get pods
echo "UI: https://gravitino.172.30.1.145.sslip.io  (user admin, password: kubectl -n gravitino get secret gravitino-ui-login -o jsonpath='{.data.password}' | base64 -d)"
