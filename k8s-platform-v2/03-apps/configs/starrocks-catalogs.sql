-- StarRocks external catalogs + internal databases (applied by deploy-starrocks.sh)
-- Idempotent: safe to re-run. ${MINIO_APP_ACCESS_KEY} / ${MINIO_APP_SECRET_KEY} come from secret default/minio-app-creds via envsubst.
-- Hosts are fully qualified because StarRocks runs in the "starrocks" namespace, MinIO/HMS in "default".

CREATE EXTERNAL CATALOG IF NOT EXISTS `delta_test`
PROPERTIES (
  "type" = "deltalake",
  "hive.metastore.uris" = "thrift://hive-metastore.default.svc.cluster.local:9083",
  "aws.s3.endpoint" = "http://minio.default.svc.cluster.local:9000",
  "aws.s3.access_key" = "${MINIO_APP_ACCESS_KEY}",
  "aws.s3.secret_key" = "${MINIO_APP_SECRET_KEY}",
  "aws.s3.enable_path_style_access" = "true",
  "aws.s3.use_instance_profile" = "false"
);

CREATE EXTERNAL CATALOG IF NOT EXISTS `iceberg_minio`
PROPERTIES (
  "type" = "iceberg",
  "iceberg.catalog.type" = "hive",
  "hive.metastore.uris" = "thrift://hive-metastore.default.svc.cluster.local:9083",
  "aws.s3.endpoint" = "http://minio.default.svc.cluster.local:9000",
  "aws.s3.access_key" = "${MINIO_APP_ACCESS_KEY}",
  "aws.s3.secret_key" = "${MINIO_APP_SECRET_KEY}",
  "aws.s3.enable_ssl" = "false",
  "aws.s3.enable_path_style_access" = "true"
);

CREATE EXTERNAL CATALOG IF NOT EXISTS `nav_delta_catalog`
PROPERTIES (
  "type" = "deltalake",
  "hive.metastore.type" = "hive",
  "hive.metastore.uris" = "thrift://hive-metastore.default.svc.cluster.local:9083",
  "aws.s3.endpoint" = "http://minio.default.svc.cluster.local:9000",
  "aws.s3.access_key" = "${MINIO_APP_ACCESS_KEY}",
  "aws.s3.secret_key" = "${MINIO_APP_SECRET_KEY}",
  "aws.s3.enable_ssl" = "false",
  "aws.s3.enable_path_style_access" = "true"
);

-- CREATE ... IF NOT EXISTS leaves existing catalogs untouched, so keep their MinIO keys in sync on every run
ALTER CATALOG `delta_test` SET ("aws.s3.access_key" = "${MINIO_APP_ACCESS_KEY}", "aws.s3.secret_key" = "${MINIO_APP_SECRET_KEY}");
ALTER CATALOG `iceberg_minio` SET ("aws.s3.access_key" = "${MINIO_APP_ACCESS_KEY}", "aws.s3.secret_key" = "${MINIO_APP_SECRET_KEY}");
ALTER CATALOG `nav_delta_catalog` SET ("aws.s3.access_key" = "${MINIO_APP_ACCESS_KEY}", "aws.s3.secret_key" = "${MINIO_APP_SECRET_KEY}");

CREATE DATABASE IF NOT EXISTS demo;
CREATE DATABASE IF NOT EXISTS dbt_models;
