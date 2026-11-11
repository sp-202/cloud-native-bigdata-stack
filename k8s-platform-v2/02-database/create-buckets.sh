#!/bin/bash
# Wait for MinIO to be ready
echo "Waiting for MinIO..."
# Attempt to set alias until successful (serves as readiness check)
until /usr/bin/mc alias set myminio http://minio:9000 "$MINIO_ROOT_USER" "$MINIO_ROOT_PASSWORD"; do
  echo "MinIO not ready, retrying in 2s..."
  sleep 2
done

# Configure MC and Create Buckets
/usr/bin/mc mb -p myminio/warehouse;
/usr/bin/mc mb -p myminio/data;
/usr/bin/mc mb -p myminio/dags;
/usr/bin/mc mb -p myminio/notebooks;
/usr/bin/mc mb -p myminio/test-bucket;
/usr/bin/mc mb -p myminio/taxi-data;
/usr/bin/mc mb -p myminio/spark-logs;

# Buckets stay private: access only with credentials (secret minio-app-creds)

# App user for all workloads (idempotent: add updates the secret key of an existing user)
/usr/bin/mc admin user add myminio "$AWS_ACCESS_KEY_ID" "$AWS_SECRET_ACCESS_KEY"
/usr/bin/mc admin policy attach myminio readwrite --user "$AWS_ACCESS_KEY_ID" || true
# Create spark-events directory explicitly
echo "Creating spark-events directory..."
/usr/bin/mc pipe myminio/spark-logs/spark-events/.keep < /dev/null
echo "Buckets created."
exit 0
