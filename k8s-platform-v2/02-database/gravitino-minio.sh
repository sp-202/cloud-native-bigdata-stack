#!/usr/bin/env bash
# Buckets + MinIO users for Gravitino and production Spark 4.2.1, on the prod MinIO
# (default/minio). Additive only: existing buckets, users and policies are not changed. Idempotent.
#
#   bucket            policy              user (access key from)                         used by
#   gravitino-warehouse  gravitino-warehouse  gravitino/gravitino-storage S3_ACCESS_KEY_ID  Gravitino Iceberg REST
#                                                                                         (vends STS creds to Spark)
#   spark-event-logs  spark-event-logs    spark/spark-event-logs-s3 accessKey            Spark event logs (every
#                                                                                         driver) + History Server
#   dags (existing)   dags-read           spark-jobs/spark-dags-s3 accessKey             Airflow Spark jobs: READ the
#                                                                                         job scripts (git-sync mirror)
# Each user may only touch its own bucket. Same method as rotate-minio-creds.sh: mc runs inside the
# MinIO pod and the keys go in on stdin. The weekly rotation (minio-credential-rotation) only rotates
# minio-app-creds and the root user, so these users are not affected.
#
# Run after the secrets exist: 03-apps/gravitino/secrets.sh and 03-apps/spark/secrets.sh.
set -euo pipefail

secret_val() { kubectl -n "$1" get secret "$2" -o jsonpath="{.data.$3}" | base64 -d; }

# bucket_with_user <bucket> <access-key> <secret-key>   (policy name = bucket name)
bucket_with_user() {
  [[ -n "$2" && -n "$3" ]] || { echo "missing keys for bucket $1" >&2; return 1; }
  printf '%s\n%s\n%s\n' "$1" "$2" "$3" | kubectl -n default exec -i deploy/minio -- sh -ec '
    read -r B; read -r AK; read -r SK
    export HOME=/tmp
    mc alias set l http://localhost:9000 "$MINIO_ROOT_USER" "$MINIO_ROOT_PASSWORD" >/dev/null
    mc mb --ignore-existing "l/$B" >/dev/null
    printf "%s" "{\"Version\":\"2012-10-17\",\"Statement\":[
      {\"Effect\":\"Allow\",\"Action\":[\"s3:GetBucketLocation\",\"s3:ListBucket\",\"s3:ListBucketMultipartUploads\"],
       \"Resource\":[\"arn:aws:s3:::$B\"]},
      {\"Effect\":\"Allow\",\"Action\":[\"s3:GetObject\",\"s3:PutObject\",\"s3:DeleteObject\",\"s3:AbortMultipartUpload\",\"s3:ListMultipartUploadParts\"],
       \"Resource\":[\"arn:aws:s3:::$B/*\"]}]}" > "/tmp/policy-$B.json"
    mc admin policy create l "$B" "/tmp/policy-$B.json" >/dev/null
    rm -f "/tmp/policy-$B.json"
    mc admin user add l "$AK" "$SK" >/dev/null
    mc admin policy attach l "$B" --user "$AK" >/dev/null 2>&1 || true
  '
  echo "prod minio: bucket $1 + its user ready"
}

bucket_with_user gravitino-warehouse \
  "$(secret_val gravitino gravitino-storage S3_ACCESS_KEY_ID)" \
  "$(secret_val gravitino gravitino-storage S3_SECRET_ACCESS_KEY)"

if kubectl -n spark get secret spark-event-logs-s3 >/dev/null 2>&1; then
  bucket_with_user spark-event-logs \
    "$(secret_val spark spark-event-logs-s3 accessKey)" \
    "$(secret_val spark spark-event-logs-s3 secretKey)"
fi

# bucket_reader <bucket> <access-key> <secret-key>: read-only user on an EXISTING bucket
# (policy <bucket>-read; the bucket itself is not created or changed).
bucket_reader() {
  [[ -n "$2" && -n "$3" ]] || { echo "missing keys for reader of $1" >&2; return 1; }
  printf '%s\n%s\n%s\n' "$1" "$2" "$3" | kubectl -n default exec -i deploy/minio -- sh -ec '
    read -r B; read -r AK; read -r SK
    export HOME=/tmp
    mc alias set l http://localhost:9000 "$MINIO_ROOT_USER" "$MINIO_ROOT_PASSWORD" >/dev/null
    printf "%s" "{\"Version\":\"2012-10-17\",\"Statement\":[
      {\"Effect\":\"Allow\",\"Action\":[\"s3:GetBucketLocation\",\"s3:ListBucket\"],\"Resource\":[\"arn:aws:s3:::$B\"]},
      {\"Effect\":\"Allow\",\"Action\":[\"s3:GetObject\"],\"Resource\":[\"arn:aws:s3:::$B/*\"]}]}" > "/tmp/policy-$B-read.json"
    mc admin policy create l "$B-read" "/tmp/policy-$B-read.json" >/dev/null
    rm -f "/tmp/policy-$B-read.json"
    mc admin user add l "$AK" "$SK" >/dev/null
    mc admin policy attach l "$B-read" --user "$AK" >/dev/null 2>&1 || true
  '
  echo "prod minio: read-only user for bucket $1 ready"
}

if kubectl -n spark-jobs get secret spark-dags-s3 >/dev/null 2>&1; then
  bucket_reader dags \
    "$(secret_val spark-jobs spark-dags-s3 accessKey)" \
    "$(secret_val spark-jobs spark-dags-s3 secretKey)"
fi
