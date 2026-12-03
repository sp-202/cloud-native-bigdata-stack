-- StarRocks external catalogs captured from starrocks-fe-0 (3.3.21) on 2026-10-28
-- Credentials replaced by placeholders; fill from .env (MINIO_ROOT_USER / MINIO_ROOT_PASSWORD) via envsubst

CREATE EXTERNAL CATALOG `delta_test`
PROPERTIES ("aws.s3.access_key"  =  "${MINIO_ROOT_USER}",
"aws.s3.secret_key"  =  "${MINIO_ROOT_PASSWORD}",
"aws.s3.endpoint"  =  "http://minio:9000",
"aws.s3.enable_path_style_access"  =  "true",
"aws.s3.use_instance_profile"  =  "false",
"hive.metastore.uris"  =  "thrift://hive-metastore:9083",
"type"  =  "deltalake"
)
;

CREATE EXTERNAL CATALOG `iceberg_minio`
PROPERTIES ("aws.s3.access_key"  =  "${MINIO_ROOT_USER}",
"aws.s3.secret_key"  =  "${MINIO_ROOT_PASSWORD}",
"aws.s3.enable_ssl"  =  "false",
"aws.s3.endpoint"  =  "http://minio.default.svc.cluster.local:9000",
"aws.s3.enable_path_style_access"  =  "true",
"hive.metastore.uris"  =  "thrift://hive-metastore.default.svc.cluster.local:9083",
"type"  =  "iceberg",
"iceberg.catalog.type"  =  "hive"
)
;

CREATE EXTERNAL CATALOG `nav_delta_catalog`
PROPERTIES ("aws.s3.access_key"  =  "${MINIO_ROOT_USER}",
"hive.metastore.type"  =  "hive",
"aws.s3.secret_key"  =  "${MINIO_ROOT_PASSWORD}",
"aws.s3.enable_ssl"  =  "false",
"aws.s3.endpoint"  =  "http://minio.default.svc.cluster.local:9000",
"aws.s3.enable_path_style_access"  =  "true",
"hive.metastore.uris"  =  "thrift://hive-metastore.default.svc.cluster.local:9083",
"type"  =  "deltalake"
)
;

