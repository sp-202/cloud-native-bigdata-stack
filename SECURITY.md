# Credentials

No password or key is stored in git, `.env` or a manifest. Every one is a random value in a Kubernetes Secret
(namespace `default` unless noted), created once by `02-database/minio-secrets.sh` and `02-database/db-secrets.sh`
(both run by `deploy-v2.sh` / `deploy-gke.sh`; they never overwrite an existing secret).

Secrets are encrypted at rest (k3s `secrets-encryption: true` in `/etc/rancher/k3s/config.yaml`, AES-CBC,
enabled 2026-11-11). The key is `/var/lib/rancher/k3s/server/cred/encryption-config.json`; keep a copy off
the server, because a restored datastore without it cannot decrypt any secret. Check with
`sudo k3s secrets-encrypt status`. This protects disks and backups, not a live root login.

Read a value:

```bash
kubectl get secret <name> -o jsonpath='{.data.<key>}' | base64 -d; echo
```

| Secret | Keys | Used by |
|---|---|---|
| `minio-root-creds` | `MINIO_ROOT_USER`, `MINIO_ROOT_PASSWORD` | MinIO console login (`minio.<domain>`), bucket job, rotation job |
| `minio-app-creds` | `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` | All workloads: Spark Connect, Spark batch jobs (DAG templates), Hive, History Server, git-sync, Postgres backup, StarRocks catalogs |
| `postgres-creds` | `password` | Postgres superuser `postgres` (backup CronJob) |
| `hive-db-creds` | `password` | Postgres role `hive` (Hive metastore, `${env.HIVE_DB_PASSWORD}` in `hive-site.xml`) |
| `airflow-db-creds` | `password`, `sql_alchemy_conn` | Postgres role `airflow` |
| `airflow-fernet` | `fernet_key` | Airflow encryption of stored connections/variables |
| `airflow-db-creds` → `airflow/airflow-metadata` | `connection` | Airflow 3 metadata DB `airflow3` (role `airflow`), built by `deploy-airflow.sh` |
| `airflow-fernet` → `airflow/airflow-fernet` | `fernet-key` (same value) | Airflow 3 encryption of stored connections; must never change |
| `airflow/airflow-api-secret`, `airflow/airflow-jwt` | `api-secret-key`, `jwt-secret` | Airflow 3 API server / task JWT signing (random, created once) |
| `airflow/airflow-admin-creds` | `username`, `password`, `previous-password` | Airflow web login (`airflow.<domain>`). **Rotated weekly** (Sun 20:00 UTC) by CronJob `airflow/airflow-admin-rotation`, verified by a real login, rolled back on failure. Rotate now: `kubectl -n airflow create job --from=cronjob/airflow-admin-rotation airflow-admin-rotate-now` |
| `airflow-admin-creds` (default) | `username`, `password` | Retired Airflow 2.7 login (rollback only) |
| `superset-db-creds`, `superset/superset-db` | `password` (same value) | Postgres role `superset` |
| `grafana-admin-creds` | `admin-user`, `admin-password` | Grafana login (`grafana.<domain>`) |
| `superset/superset-claude-mcp-login`, `superset/superset-mcp-token` | `password`, `token` | Superset REST/MCP access for user `claude-mcp` |

## HTTPS and exposed ports

- Every `<app>.<domain>` host is served over HTTPS with a wildcard certificate signed by the platform's
  private CA (`04-configs/platform-tls.sh`, Traefik TLSStore `default`; renew yearly by deleting secret
  `kube-system/platform-wildcard-tls` and re-running the script). Clients trust the CA once:
  `kubectl get configmap spark-connect-ca-cert -o jsonpath='{.data.ca\.crt}' > platform-ca.crt`.
- Plain HTTP is never served: Traefik redirects port 80 to HTTPS (301, 308 for non-GET), see
  `04-configs/traefik-config.yaml`.
- The only ports open on the node: Traefik 80 (redirect only) and 443, and the StarRocks MySQL port 30930
  (`03-apps/starrocks-mysql-nodeport.yaml`). Every other service is ClusterIP.

## MinIO

- Workloads use the app user, never root. The app user has the `readwrite` policy and no admin rights.
- All buckets are private (no anonymous access). The S3 API is reachable only inside the cluster
  (`minio.default.svc:9000`); the console is exposed only through the ingress host `minio.<domain>`.
- Spark and Hive take the key from the environment (`AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY`); do not put
  `fs.s3a.access.key` / `fs.s3a.secret.key` in any config or SparkApplication.

### Weekly rotation

CronJob `minio-credential-rotation` (Sunday 19:45 UTC, script `02-database/rotate-minio-creds.sh`):

1. Creates a new app user/key, updates `minio-app-creds` and the StarRocks catalogs, and restarts the
   long-running consumers one at a time. The replaced key stays valid until the next run, then it is removed.
2. Rotates the root login (MinIO restarts for a few seconds) and rolls back if the new login fails.

It waits for running Spark batch jobs first. Run it by hand (`ROTATE=app|root|all`):

```bash
kubectl create job --from=cronjob/minio-credential-rotation minio-rotate-now
kubectl logs -f job/minio-rotate-now
```

## Database passwords

Changing a Postgres role password means updating the secret and the role together, then restarting its users
(existing connections survive `ALTER ROLE`, new ones need the new password):

```bash
NEW=$(openssl rand -base64 64 | tr -dc 'A-Za-z0-9' | head -c 32)
kubectl create secret generic hive-db-creds --from-literal=password="$NEW" --dry-run=client -o yaml | kubectl apply -f -
printf '%s\n' "$NEW" | kubectl exec -i deploy/postgres -- bash -c \
  'read -r P; psql -U postgres -q -v p="$P" <<< "ALTER ROLE hive PASSWORD :'"'"'p'"'"';"'
# then delete-and-reapply the hive-metastore Deployment
```

For `airflow`, also update `sql_alchemy_conn` in `airflow-db-creds`. For `superset`, update both
`superset-db-creds` and `superset/superset-db`. For the Airflow Fernet key, set `fernet_key` to `new,old`,
restart Airflow, run `airflow rotate-fernet-key`, then set it to `new` and restart again.
