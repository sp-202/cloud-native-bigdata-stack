#!/usr/bin/env bash
# =============================================================================
# Deploy PRODUCTION Spark 4.2.1 (replaced the Spark 4.0.1 stack in default on 2026-12-04,
# see retire-old-spark.sh). Catalog "lakehouse" = Gravitino Iceberg REST (deploy-gravitino.sh first);
# table data in prod MinIO bucket gravitino-warehouse with credentials vended by Gravitino.
# =============================================================================
# Namespace spark (spark/):
#   spark-connect   Spark Connect server. Executors 0..1 (2 cores, 6Gi); one starts when a query
#                   needs it and leaves after 120 s idle (300 s if it cached data).
#                   in-cluster  sc://spark-connect.spark.svc.cluster.local:15002/;token=...
#                   outside     sc://spark-connect.<domain>:443/;use_ssl=true;token=...  (private CA spark-connect-ca)
#                   token:      kubectl -n spark get secret spark-connect-token -o jsonpath='{.data.token}' | base64 -d; echo
#   spark-history   History Server (Connect server + every Airflow job)
#   oauth2-proxy    UI login (same login as Gravitino)
#   https://spark.<domain>, https://spark-history.<domain>   (admin IP + login)
# Namespace spark-jobs (spark-jobs/):
#   the Airflow Spark jobs (KubernetesPodOperator from namespace airflow, airflow-dags:
#   dags/spark_lakehouse_template.yaml) and manual runs (spark-jobs/run-batch.sh).
# Both: ConfigMap spark-defaults (spark/spark-defaults.conf + spark/executor-pod-template.yaml),
# event logs to prod MinIO bucket spark-event-logs (own user).
#
#   ./deploy-spark.sh           everything
#   ./deploy-spark.sh connect   only re-create the Spark Connect server (delete, then apply)
#   ./deploy-spark.sh config    only re-create ConfigMap spark-defaults (then: connect)
# Smoke test: 05-tests/spark/run-smoke-test.sh
# =============================================================================
set -euo pipefail
cd "$(dirname "$0")"

step() { echo; echo "=== $*"; }

deploy_config() {
  step "ConfigMap spark-defaults (spark, spark-jobs)"
  for ns in spark spark-jobs; do
    kubectl -n "$ns" create configmap spark-defaults \
      --from-file=spark-defaults.conf=spark/spark-defaults.conf \
      --from-file=executor-pod-template.yaml=spark/executor-pod-template.yaml \
      --dry-run=client -o yaml | kubectl apply -f -
  done
}

deploy_connect() {
  step "Spark Connect server (delete, then apply: single node)"
  kubectl -n spark delete deployment spark-connect --ignore-not-found --wait=true
  kubectl -n spark wait --for=delete pod -l app=spark-connect --timeout=180s 2>/dev/null || true
  kubectl apply -f spark/spark-connect.yaml
  kubectl -n spark rollout status deployment/spark-connect --timeout=600s
}

case "${1:-}" in
  connect) deploy_connect; exit 0 ;;
  config)  deploy_config;  exit 0 ;;
  "") ;;
  *) echo "usage: $0 [connect|config]" >&2; exit 1 ;;
esac

kubectl -n gravitino get deploy gravitino-gravitino-helm >/dev/null 2>&1 \
  || { echo "Gravitino is not deployed: run deploy-gravitino.sh first" >&2; exit 1; }

step "Namespaces spark + spark-jobs, quotas"
kubectl apply -f spark/namespace.yaml

step "RBAC: service accounts, driver Roles, Airflow launcher, network policies"
kubectl apply -f spark/rbac.yaml
kubectl apply -f gravitino/rbac.yaml   # lets spark + spark-jobs reach the Iceberg REST API

step "Secrets"
./spark/secrets.sh

step "Prod MinIO: buckets + users (additive)"
../02-database/gravitino-minio.sh

deploy_config
deploy_connect

step "History Server"
kubectl apply -f spark/history-server.yaml
kubectl -n spark rollout status deployment/spark-history --timeout=300s

step "HTTPS ingresses (admin IP + login)"
./spark/ui-ingress.sh

step "Done"
kubectl -n spark get pods
