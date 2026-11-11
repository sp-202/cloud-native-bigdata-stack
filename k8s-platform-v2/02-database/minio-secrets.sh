#!/bin/bash
# =============================================================================
# Ensure the MinIO credential secrets exist (namespace "default"). Never overwrites.
# =============================================================================
#   minio-root-creds  MINIO_ROOT_USER, MINIO_ROOT_PASSWORD
#                     Console/admin login. Used only by MinIO itself, the bucket job and rotation.
#   minio-app-creds   AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY
#                     MinIO user with the readwrite policy, used by every workload
#                     (Spark, Hive, StarRocks, Airflow git-sync, backups). The user itself is
#                     created by the minio-create-buckets job.
# Values are random and live only in these secrets: never in git, .env or manifests.
# Read one:  kubectl get secret minio-root-creds -o jsonpath='{.data.MINIO_ROOT_PASSWORD}' | base64 -d
# =============================================================================

set -e
NAMESPACE="${NAMESPACE:-default}"

rand() { openssl rand -base64 96 | tr -dc "$1" | head -c "$2"; }

if ! kubectl -n "$NAMESPACE" get secret minio-root-creds >/dev/null 2>&1; then
    echo "🔑 Creating secret minio-root-creds (random)..."
    kubectl -n "$NAMESPACE" create secret generic minio-root-creds \
        --from-literal=MINIO_ROOT_USER="adm$(rand 'a-z0-9' 13)" \
        --from-literal=MINIO_ROOT_PASSWORD="$(rand 'A-Za-z0-9' 40)"
    kubectl -n "$NAMESPACE" label secret minio-root-creds app.kubernetes.io/part-of=minio >/dev/null
fi

if ! kubectl -n "$NAMESPACE" get secret minio-app-creds >/dev/null 2>&1; then
    echo "🔑 Creating secret minio-app-creds (random)..."
    kubectl -n "$NAMESPACE" create secret generic minio-app-creds \
        --from-literal=AWS_ACCESS_KEY_ID="SVC$(rand 'A-Z0-9' 17)" \
        --from-literal=AWS_SECRET_ACCESS_KEY="$(rand 'A-Za-z0-9' 40)"
    kubectl -n "$NAMESPACE" label secret minio-app-creds app.kubernetes.io/part-of=minio >/dev/null
fi
