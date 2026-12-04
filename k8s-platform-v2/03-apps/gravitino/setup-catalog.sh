#!/usr/bin/env bash
# Gravitino objects, created as service admin "admin". Idempotent.
#   metalake lakehouse          owner admin
#   catalog  lakehouse          lakehouse-iceberg; same name in Spark and StarRocks, so a table is
#                               lakehouse.<schema>.<table> everywhere (the JDBC backend name stays
#                               "iceberg": it keys the tables in DB gravitino_iceberg); served to Spark by the Iceberg REST service
#                               (dynamic-config-provider, values.yaml):
#                                 JDBC backend   prod Postgres DB gravitino_iceberg
#                                 warehouse      s3://gravitino-warehouse/iceberg (prod MinIO)
#                                 credentials    s3-token: short-lived MinIO STS creds per table
#   user     spark              what Spark authenticates as (rest.auth.basic.username)
#   role     spark_rw           on catalog lakehouse: use, create/use schemas, create/read/write tables
#   user     starrocks          StarRocks external catalog "lakehouse"
#   role     starrocks_ro       on catalog lakehouse: use, use schemas, read tables (no writes)
#
# Runs inside the Gravitino pod: the DB password and S3 keys come from that pod's env (Secret
# gravitino-conf-secrets) and never leave the cluster. The API hides them (only keys are listed).
set -euo pipefail

kubectl -n gravitino exec -i deploy/gravitino-gravitino-helm -c gravitino-helm -- bash -s <<'EOF'
set -euo pipefail
API=http://localhost:8090/api
M=$API/metalakes/lakehouse
# Act as the service admin "admin" (simple authenticator: user name from the Basic header).
H=(-H "Accept: application/vnd.gravitino.v1+json" -H "Content-Type: application/json"
   -H "Authorization: Basic $(printf 'admin:unused' | base64)")

call() {  # call <method> <url> [json] -> fails on a non-2xx answer
  local out code
  out=$(curl -s -w '\n%{http_code}' "${H[@]}" -X "$1" "$2" ${3:+-d "$3"})
  code=$(echo "$out" | tail -1)
  [[ "$code" == 2* ]] || { echo "$1 $2 -> $code: $(echo "$out" | head -1 | cut -c1-300)" >&2; return 1; }
}
exists() { [ "$(curl -s -o /dev/null -w '%{http_code}' "${H[@]}" "$1")" = 200 ]; }

if exists $M; then echo "metalake lakehouse: exists"; else
  call POST $API/metalakes '{"name":"lakehouse","comment":"Lakehouse (Spark 4.2.1 + Iceberg REST)","properties":{}}'
  echo "metalake lakehouse: created"
fi

# Catalog properties. Secrets come from this pod's env.
props=$(cat <<JSON
{"catalog-backend":"jdbc",
 "catalog-backend-name":"iceberg",
 "uri":"jdbc:postgresql://postgres.default.svc.cluster.local:5432/gravitino_iceberg",
 "jdbc-user":"gravitino",
 "jdbc-password":"${GRAVITINO_DB_PASSWORD}",
 "jdbc-driver":"org.postgresql.Driver",
 "jdbc-initialize":"true",
 "warehouse":"s3://gravitino-warehouse/iceberg",
 "io-impl":"org.apache.iceberg.aws.s3.S3FileIO",
 "s3-access-key-id":"${S3_ACCESS_KEY_ID}",
 "s3-secret-access-key":"${S3_SECRET_ACCESS_KEY}",
 "s3-endpoint":"http://minio.default.svc.cluster.local:9000",
 "s3-region":"us-east-1",
 "s3-path-style-access":"true",
 "credential-providers":"s3-token",
 "s3-role-arn":"arn:aws:iam::000000000000:role/gravitino-minio",
 "s3-token-service-endpoint":"http://minio.default.svc.cluster.local:9000"}
JSON
)
if exists $M/catalogs/lakehouse; then
  # Keep the changeable properties in sync (rotated keys, credential vending). Backend, URI,
  # warehouse, io-impl and the JDBC driver are fixed once the catalog exists.
  updates=$(echo "$props" | python3 -c 'import json,sys; p=json.load(sys.stdin); keep=("jdbc-password","s3-access-key-id","s3-secret-access-key","s3-endpoint","s3-region","s3-path-style-access","credential-providers","s3-role-arn","s3-token-service-endpoint"); print(json.dumps({"updates":[{"@type":"setProperty","property":k,"value":p[k]} for k in keep]}))')
  call PUT $M/catalogs/lakehouse "$updates"
  echo "catalog lakehouse: exists, properties synced"
else
  call POST $M/catalogs "{\"name\":\"lakehouse\",\"type\":\"RELATIONAL\",\"provider\":\"lakehouse-iceberg\",\"comment\":\"Iceberg tables (Spark, StarRocks) over Iceberg REST\",\"properties\":$props}"
  echo "catalog lakehouse: created"
fi

# Spark's identity and its privileges.
if exists $M/users/spark; then echo "user spark: exists"; else
  call POST $M/users '{"name":"spark"}'; echo "user spark: created"
fi
if exists $M/roles/spark_rw; then echo "role spark_rw: exists"; else
  call POST $M/roles '{"name":"spark_rw","properties":{},"securableObjects":[
    {"fullName":"lakehouse","type":"CATALOG","privileges":[
      {"name":"use_catalog","condition":"allow"},
      {"name":"use_schema","condition":"allow"},
      {"name":"create_schema","condition":"allow"},
      {"name":"create_table","condition":"allow"},
      {"name":"select_table","condition":"allow"},
      {"name":"modify_table","condition":"allow"}]}]}'
  echo "role spark_rw: created"
fi
call PUT $M/permissions/users/spark/grant '{"roleNames":["spark_rw"]}' && echo "role spark_rw granted to spark"

# StarRocks (external catalog "lakehouse", 03-apps/starrocks-gravitino-catalog.sh): read-only.
if exists $M/users/starrocks; then echo "user starrocks: exists"; else
  call POST $M/users '{"name":"starrocks"}'; echo "user starrocks: created"
fi
if exists $M/roles/starrocks_ro; then echo "role starrocks_ro: exists"; else
  call POST $M/roles '{"name":"starrocks_ro","properties":{},"securableObjects":[
    {"fullName":"lakehouse","type":"CATALOG","privileges":[
      {"name":"use_catalog","condition":"allow"},
      {"name":"use_schema","condition":"allow"},
      {"name":"select_table","condition":"allow"}]}]}'
  echo "role starrocks_ro: created"
fi
call PUT $M/permissions/users/starrocks/grant '{"roleNames":["starrocks_ro"]}' && echo "role starrocks_ro granted to starrocks"

curl -s "${H[@]}" $M/catalogs/lakehouse \
  | python3 -c 'import sys,json; c=json.load(sys.stdin)["catalog"]; print("catalog properties visible via API:", sorted(c.get("properties",{}).keys()))'
EOF
