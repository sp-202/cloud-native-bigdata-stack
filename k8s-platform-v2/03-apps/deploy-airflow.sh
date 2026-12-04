#!/bin/bash
# =============================================================================
# Deploy Airflow 3.4 with the official Helm chart (apache-airflow/airflow 1.22.0), namespace "airflow"
# =============================================================================
# - LocalExecutor (tasks run in the scheduler pod), API server, DAG processor; no Redis/Celery/triggerer
# - Metadata DB: database "airflow3" on the shared PostgreSQL 17 (postgres.default), role "airflow"
# - DAGs: git-sync sidecar, repo sp-202/airflow-dags (branch in airflow/values.yaml), subPath dags/
#   default/airflow-git-sync keeps mirroring the repo to MinIO s3a://dags/ and the shared PVC for Spark.
# - Spark jobs are submitted into namespace "default" (airflow/spark-rbac.yaml)
#
# Secrets in "airflow", created here from existing ones (never random where data depends on them):
#   airflow-fernet      <- default/airflow-fernet (fernet_key). Must stay the same: it decrypts connections.
#   airflow-metadata    <- default/airflow-db-creds password, database airflow3
#   airflow-api-secret, airflow-jwt   random, created once
#
# Database "airflow3" must exist first (copy of "airflow"; the migrate Job upgrades it to the 3.4 schema).
# Safe to re-run.
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
NAMESPACE="airflow"
CHART_VERSION="1.22.0"
METADATA_DB="airflow3"

echo "=============================================="
echo "🚀 Deploying Airflow 3 (Helm chart $CHART_VERSION)"
echo "=============================================="

kubectl create namespace "$NAMESPACE" --dry-run=client -o yaml | kubectl apply -f -

if ! kubectl exec deploy/postgres -- psql -U postgres -tAc "select 1 from pg_database where datname='$METADATA_DB'" | grep -q 1; then
    echo "❌ Database $METADATA_DB does not exist on postgres.default. Create it first (copy of 'airflow')."
    exit 1
fi

b64d() { base64 -d; }

# Fernet key: copied, never generated
FERNET=$(kubectl get secret airflow-fernet -n default -o jsonpath='{.data.fernet_key}' | b64d)
kubectl -n "$NAMESPACE" create secret generic airflow-fernet --from-literal=fernet-key="$FERNET" \
    --dry-run=client -o yaml | kubectl apply -f -

# Metadata DB connection (password URL-encoded)
DB_PASS=$(kubectl get secret airflow-db-creds -n default -o jsonpath='{.data.password}' | b64d)
DB_PASS_ENC=$(python3 -c 'import sys,urllib.parse;print(urllib.parse.quote(sys.argv[1], safe=""))' "$DB_PASS")
kubectl -n "$NAMESPACE" create secret generic airflow-metadata \
    --from-literal=connection="postgresql://airflow:${DB_PASS_ENC}@postgres.default.svc.cluster.local:5432/${METADATA_DB}" \
    --dry-run=client -o yaml | kubectl apply -f -

# API secret key and JWT signing key: random, created once
for pair in airflow-api-secret:api-secret-key airflow-jwt:jwt-secret; do
    name=${pair%%:*}; key=${pair#*:}
    if ! kubectl -n "$NAMESPACE" get secret "$name" >/dev/null 2>&1; then
        kubectl -n "$NAMESPACE" create secret generic "$name" --from-literal="$key=$(openssl rand -hex 32)"
    fi
done

# Admin login (FAB user, lives in the DB): seeded once from the old Airflow's secret, then rotated
# weekly by CronJob airflow-admin-rotation (airflow/admin-rotation.yaml, script airflow/rotate_admin.py)
if ! kubectl -n "$NAMESPACE" get secret airflow-admin-creds >/dev/null 2>&1; then
    kubectl -n "$NAMESPACE" create secret generic airflow-admin-creds \
        --from-literal=username="$(kubectl get secret airflow-admin-creds -n default -o jsonpath='{.data.username}' | b64d)" \
        --from-literal=password="$(kubectl get secret airflow-admin-creds -n default -o jsonpath='{.data.password}' | b64d)"
fi
kubectl -n "$NAMESPACE" create configmap airflow-admin-rotation-script \
    --from-file=rotate_admin.py="$SCRIPT_DIR/airflow/rotate_admin.py" --dry-run=client -o yaml | kubectl apply -f -

kubectl apply -f "$SCRIPT_DIR/airflow/spark-rbac.yaml"
kubectl apply -f "$SCRIPT_DIR/airflow/logs-pvc.yaml"
kubectl apply -f "$SCRIPT_DIR/airflow/admin-rotation.yaml"

helm repo add apache-airflow https://airflow.apache.org >/dev/null 2>&1 || true
helm repo update apache-airflow >/dev/null
helm upgrade --install airflow apache-airflow/airflow \
    --namespace "$NAMESPACE" --version "$CHART_VERSION" \
    -f "$SCRIPT_DIR/airflow/values.yaml" \
    --wait --timeout 15m

# Pool for the Spark jobs (airflow-dags: dags/lakehouse_spark.py): keeps them inside the spark-jobs
# quota (03-apps/spark/namespace.yaml); small job 1 slot, inventory 4. Idempotent.
kubectl -n "$NAMESPACE" exec airflow-scheduler-0 -c scheduler -- \
    airflow pools set spark_jobs 6 "Spark jobs in namespace spark-jobs: small job 1 slot, inventory 4 (quota 10 CPU / 24Gi)" >/dev/null

kubectl -n "$NAMESPACE" get pods
echo "✅ Airflow 3 deployed. UI: kubectl -n $NAMESPACE port-forward svc/airflow-api-server 8080:8080"
