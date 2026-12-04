#!/usr/bin/env bash
# StarRocks external catalog "lakehouse": the Iceberg tables of Gravitino (metalake lakehouse,
# catalog lakehouse; same name as in Spark) over the Iceberg REST API, read-only. Additive: StarRocks' other catalogs
# (nav_delta_catalog, iceberg_minio, ...) are not touched.
#   SELECT ... FROM lakehouse.nav_raw_data.raw_data;
# - REST: http://gravitino.gravitino.svc.cluster.local:9001/iceberg/ (NetworkPolicy allows ns starrocks)
# - Identity: Gravitino user "starrocks", role starrocks_ro (use + select only), see
#   gravitino/setup-catalog.sh. Gravitino's simple authenticator takes the user name from the
#   Basic header; the password part is not checked.
# - S3: credentials vended by Gravitino per table (no MinIO keys in StarRocks).
# Idempotent: drops and re-creates the catalog (no data is stored in it).
set -euo pipefail

basic=$(printf 'starrocks:unused' | base64)
pw=$(kubectl -n starrocks get secret starrocks-root-password -o jsonpath='{.data.password}' | base64 -d)

{
  cat <<SQL
DROP CATALOG IF EXISTS gravitino;
DROP CATALOG IF EXISTS lakehouse;
CREATE EXTERNAL CATALOG lakehouse
COMMENT "Gravitino catalog lakehouse (Iceberg REST, read-only user starrocks)"
PROPERTIES (
  "type" = "iceberg",
  "iceberg.catalog.type" = "rest",
  "iceberg.catalog.uri" = "http://gravitino.gravitino.svc.cluster.local:9001/iceberg/",
  "iceberg.catalog.warehouse" = "lakehouse",
  "iceberg.catalog.vended-credentials-enabled" = "true",
  "iceberg.catalog.header.Authorization" = "Basic ${basic}",
  "aws.s3.endpoint" = "http://minio.default.svc.cluster.local:9000",
  "aws.s3.enable_path_style_access" = "true",
  "aws.s3.enable_ssl" = "false",
  "aws.s3.region" = "us-east-1"
);
SQL
} | kubectl -n starrocks exec -i kube-starrocks-fe-0 -- env MYSQL_PWD="$pw" mysql -h127.0.0.1 -P9030 -uroot
unset pw
echo "StarRocks catalog lakehouse created"
