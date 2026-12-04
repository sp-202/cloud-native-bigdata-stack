# Migration: Spark 4.2.1 + Apache Gravitino (Iceberg REST), next to the current stack

Goal: move workloads from Spark 4.0.1 + Hive Metastore (Delta) to Spark 4.2.1 + Gravitino 1.3.1
(Iceberg REST catalog with a web UI). Both stacks run side by side until every workload has moved;
then the old one is retired. Polaris was tried first and dropped (2026-12-03); nothing of it is left.

All deployable files live in `k8s-platform-v2/` (same structure as the rest of the platform). This
folder holds only the plan.

## Where things are

| What | File | Runs in |
|---|---|---|
| Postgres role `gravitino`, DBs `gravitino` + `gravitino_iceberg` | `02-database/gravitino-postgres.sh` | prod Postgres (`default/postgres`), additive |
| Buckets `gravitino-warehouse`, `spark-event-logs`, read-only user for `dags` + one user per bucket | `02-database/gravitino-minio.sh` | prod MinIO (`default/minio`), additive |
| Gravitino 1.3.1 (official chart, Helm) | `03-apps/deploy-gravitino.sh`, `03-apps/gravitino/` | ns `gravitino` |
| Spark 4.2.1 Connect + History Server | `03-apps/deploy-spark.sh`, `03-apps/spark/`, `03-apps/spark-jobs/` | ns `spark` (Connect, History, login), `spark-jobs` (Airflow + manual jobs) |
| Smoke test | `05-tests/spark/run-smoke-test.sh` | ns `spark` |
| UI login page (oauth2-proxy, Helm) | `03-apps/ui-auth/` (installed by the ingress scripts) | ns `gravitino`, `spark` |

Deploy order: `03-apps/deploy-gravitino.sh`, then `03-apps/deploy-spark.sh` (each is
idempotent; each runs the `02-database` scripts it needs).

## Endpoints

| | |
|---|---|
| Gravitino UI | https://gravitino.172.30.1.145.sslip.io |
| Spark UI (live) | https://spark.172.30.1.145.sslip.io |
| Spark History Server | https://spark-history.172.30.1.145.sslip.io |
| Iceberg REST (in-cluster) | `http://gravitino.gravitino.svc.cluster.local:9001/iceberg/` |
| Spark Connect (in-cluster) | `sc://spark-connect.spark.svc.cluster.local:15002/;token=<secret spark/spark-connect-token>` |

UIs: HTTPS (platform wildcard cert, HTTP redirected), admin IP only, then the platform login page
(oauth2-proxy, `03-apps/ui-auth/`; session cookie shared by all three UIs, 12 h). Gravitino then
asks for its own user name (access control): type `admin`. Login page user `admin`, password:

    kubectl -n gravitino get secret gravitino-ui-login -o jsonpath='{.data.password}' | base64 -d; echo

## Security

- **Kubernetes RBAC**: Gravitino, Spark executors and the History Server have service accounts
  without an API token. The Spark drivers (`spark-driver` in `spark` and `spark-jobs`) may only manage pods and ConfigMaps
  in their own namespace; Airflow's scheduler may only manage pods in `spark-jobs`. See `03-apps/gravitino/rbac.yaml`, `03-apps/spark/rbac.yaml`.
- **Network policies**: default deny in both namespaces. Gravitino 8090 (UI/API) only from Traefik;
  9001 (Iceberg REST) only from `spark`, `spark-jobs` and `starrocks`. Spark UIs only from
  Traefik; Spark Connect 15002 from any namespace (token required).
- **Gravitino access control**: `authorization.enable: true`, service admin `admin`, who owns
  metalake `lakehouse`. Spark is Gravitino user `spark` with role `spark_rw` on catalog `iceberg`
  (`gravitino/setup-catalog.sh`). The Iceberg REST service uses `dynamic-config-provider` (required
  with authorization), so it serves Gravitino catalog `lakehouse` (same name in Spark and StarRocks: `lakehouse.<schema>.<table>` everywhere). Other users need a Gravitino user
  + role in the metalake. Gravitino's authenticator is `simple` (user name only), which is why the
  login page and the network policies sit in front of it; OIDC would give real per-user logins.
- **Postgres**: role `gravitino` owns only its two DBs; `CONNECT` revoked from `PUBLIC`.
- **MinIO**: each user can only touch its own bucket. Spark holds no S3 keys for table data:
  Gravitino vends short-lived STS credentials per table. Not affected by the weekly MinIO rotation.
- **Secrets**: random, only in Kubernetes Secrets, never in ConfigMaps or logs.

## Change tracking ("lineage") today

Every Iceberg commit is a snapshot that records `spark.app.id`, and writes can add tags
(`snapshot-property.job`, `snapshot-property.run_id`):

```sql
SELECT committed_at, operation, summary['spark.app.id'], summary['job'], summary['run_id'],
       summary['added-records'], summary['deleted-records']
FROM lakehouse.<ns>.<table>.snapshots ORDER BY committed_at;
```

Table-level history only. Cross-table lineage needs OpenLineage (extra jar + backend): open decision.

## Stability plan and go / no-go gate

- [ ] Smoke test and a copy of one real Airflow job pass every run for N days
- [ ] Restarting Gravitino, Postgres and MinIO mid-job loses no catalog data
- [ ] Concurrent writers on one table succeed after retries
- [ ] StarRocks reads Gravitino tables (Iceberg REST catalog)
- [ ] Restore of DBs `gravitino` + `gravitino_iceberg` from the nightly `pg_dumpall` tested

## Rollout (after the gate)

1. Allow the prod Spark namespace in `gravitino/rbac.yaml` (9001), give it the 4.2.1 image and the
   `gravitino` catalog config.
2. Move workloads one at a time, least critical first: rewrite into Iceberg (`CREATE TABLE ... AS
   SELECT`) or keep the Delta table where it is for now. Run old and new DAG in parallel and compare.
3. Retire the Hive metastore and Spark 4.0.1 only after the last workload has moved and you agree.

## Rollback

Nothing existing in prod was changed, so rollback only removes what was added:

```bash
helm -n gravitino uninstall gravitino
kubectl delete namespace gravitino spark spark-jobs
# optional, deletes the data: prod Postgres DBs gravitino, gravitino_iceberg + role gravitino;
# prod MinIO buckets gravitino-warehouse, spark-event-logs + their users/policies
```

## Known risks

- The Gravitino chart's schema init is not idempotent: `deploy-gravitino.sh` runs it only when DB
  `gravitino` is empty.

- The image has **Iceberg 1.13.0-dev**, a development snapshot. Use a released Iceberg before prod.
- The Gravitino chart is from `main` (pinned commit); switch to a released chart once one can
  initialise an external Postgres.
- The image lacks the Connect client's gRPC deps (`grpcio`, ...) and ships pandas 3 (PySpark warns).
- The Spark Connect server is long-running, so its History Server entry appears only when an
  event-log file rolls (64 MB) or the server restarts. Use the live UI for the running server.
