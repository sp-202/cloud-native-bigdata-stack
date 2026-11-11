#!/bin/bash
# =============================================================================
# Weekly MinIO credential rotation (run by CronJob minio-credential-rotation)
# =============================================================================
# 1. App user (secret minio-app-creds), zero downtime:
#    - create a new MinIO user + key with the readwrite policy and verify it
#    - write it to the secret (the replaced key is kept in annotation
#      rotation/previous-access-key and stays valid until the next run, so jobs
#      started before this rotation can finish)
#    - update the StarRocks external catalogs that use a MinIO key
#    - restart the long-running consumers (scale 0 -> 1, never two pods side by side);
#      Spark batch jobs and the backup CronJob read the secret when their pods start
#    - remove the key from the rotation before (two rotations old)
# 2. Root/console login (secret minio-root-creds): new random user + password,
#    MinIO restart (a few seconds), verified, rolled back automatically on failure.
# Values never leave the cluster and are never printed.
# Rotate now:  kubectl create job --from=cronjob/minio-credential-rotation minio-rotate-now
# ROTATE=app|root|all (default all) limits a run to one part.
# =============================================================================

set -euo pipefail
NS=default
SR_NS=starrocks
SR_FE=kube-starrocks-fe-0
# Long-running workloads that read minio-app-creds at start (only restarted if running)
CONSUMERS="airflow-git-sync spark-history-server hive-metastore spark-connect-server"
ROTATE="${ROTATE:-all}"

log() { echo "[$(date -u +%FT%TZ)] $*"; }
rand() { LC_ALL=C tr -dc "$1" < /dev/urandom | head -c "$2" || true; }
secret_val() { kubectl -n "$NS" get secret "$1" -o jsonpath="{.data.$2}" | base64 -d; }

# Run mc inside the MinIO pod as root; extra values arrive on stdin
mc_root() {
    kubectl -n "$NS" exec -i deploy/minio -- sh -c "export MC_CONFIG_DIR=/tmp/.rot
mc alias set l http://localhost:9000 \"\$MINIO_ROOT_USER\" \"\$MINIO_ROOT_PASSWORD\" >/dev/null || exit 1
$1
rc=\$?; rm -rf /tmp/.rot; exit \$rc"
}

# Scale a deployment to 0 and back, so old and new pods never overlap
restart() {
    local d=$1 replicas
    replicas=$(kubectl -n "$NS" get deploy "$d" -o jsonpath='{.spec.replicas}' 2>/dev/null || echo 0)
    [ "${replicas:-0}" -gt 0 ] || { log "skip $d (not running)"; return 0; }
    kubectl -n "$NS" scale deploy "$d" --replicas=0 >/dev/null
    kubectl -n "$NS" wait --for=delete pod -l "app=$d" --timeout=300s >/dev/null 2>&1 || true
    kubectl -n "$NS" scale deploy "$d" --replicas="$replicas" >/dev/null
    kubectl -n "$NS" rollout status deploy "$d" --timeout=600s >/dev/null
    wait_serving "$d"
    log "restarted $d"
}

# A running pod is not yet a serving one (MinIO and the metastore need a few seconds to listen)
wait_serving() {
    local port
    case "$1" in
        minio) port=9000 ;;
        hive-metastore) port=9083 ;;
        spark-connect-server) port=15002 ;;
        *) return 0 ;;
    esac
    for _ in $(seq 1 60); do
        kubectl -n "$NS" exec deploy/"$1" -c "$1" -- bash -c "(echo > /dev/tcp/127.0.0.1/$port) 2>/dev/null" 2>/dev/null \
            && return 0
        sleep 5
    done
    log "WARNING: $1 not listening on $port after 5 minutes"
    return 1
}

# --- 0. Wait for running Spark batch jobs to finish (max 45 min) ---------------
for _ in $(seq 1 90); do
    n=$(kubectl -n "$NS" get pods -l spark-role=driver,sparkoperator.k8s.io/launched-by-spark-operator=true \
        --field-selector=status.phase=Running -o name | wc -l)
    [ "$n" -eq 0 ] && break
    log "waiting: $n Spark batch driver(s) running"; sleep 30
done

# --- 1. App user ---------------------------------------------------------------
if [ "$ROTATE" != root ]; then
OLD_AK=$(secret_val minio-app-creds AWS_ACCESS_KEY_ID)
PREV_AK=$(kubectl -n "$NS" get secret minio-app-creds \
    -o jsonpath='{.metadata.annotations.rotation/previous-access-key}')
NEW_AK="SVC$(rand 'A-Z0-9' 17)"
NEW_SK="$(rand 'A-Za-z0-9' 40)"

printf '%s\n%s\n' "$NEW_AK" "$NEW_SK" | mc_root 'read -r A; read -r S
mc admin user add l "$A" "$S" >/dev/null && mc admin policy attach l readwrite --user "$A" >/dev/null &&
mc alias set t http://localhost:9000 "$A" "$S" >/dev/null && mc ls t >/dev/null'
log "new app key created and verified (${NEW_AK:0:3}...)"

kubectl -n "$NS" create secret generic minio-app-creds \
    --from-literal=AWS_ACCESS_KEY_ID="$NEW_AK" --from-literal=AWS_SECRET_ACCESS_KEY="$NEW_SK" \
    --dry-run=client -o yaml \
  | kubectl label --local -f - app.kubernetes.io/part-of=minio -o yaml \
  | kubectl annotate --local -f - rotation/previous-access-key="$OLD_AK" \
        rotation/rotated-at="$(date -u +%FT%TZ)" -o yaml \
  | kubectl apply -f - >/dev/null
log "secret minio-app-creds updated"

for c in $(kubectl -n "$SR_NS" exec "$SR_FE" -- mysql -h127.0.0.1 -P9030 -uroot -N -e 'SHOW CATALOGS' 2>/dev/null | cut -f1); do
    [ "$c" = default_catalog ] && continue
    kubectl -n "$SR_NS" exec "$SR_FE" -- mysql -h127.0.0.1 -P9030 -uroot -N -e "SHOW CREATE CATALOG \`$c\`" 2>/dev/null \
        | grep -q 'aws.s3.access_key' || continue
    printf '%s\n%s\n' "$NEW_AK" "$NEW_SK" | kubectl -n "$SR_NS" exec -i "$SR_FE" -- sh -c "read -r A; read -r S
mysql -h127.0.0.1 -P9030 -uroot -e \"ALTER CATALOG \\\`$c\\\` SET (\\\"aws.s3.access_key\\\"=\\\"\$A\\\", \\\"aws.s3.secret_key\\\"=\\\"\$S\\\")\"" 2>/dev/null
    log "StarRocks catalog $c updated"
done

for d in $CONSUMERS; do restart "$d"; done

if [ -n "$PREV_AK" ] && [ "$PREV_AK" != "$NEW_AK" ] && [ "$PREV_AK" != "$OLD_AK" ]; then
    printf '%s\n' "$PREV_AK" | mc_root 'read -r A; mc admin user remove l "$A" >/dev/null' \
        && log "removed app key from two rotations ago (${PREV_AK:0:3}...)"
fi

fi

# --- 2. Root / console login ---------------------------------------------------
[ "$ROTATE" = app ] && { log "rotation complete (app only)"; exit 0; }
OLD_RU=$(secret_val minio-root-creds MINIO_ROOT_USER)
OLD_RP=$(secret_val minio-root-creds MINIO_ROOT_PASSWORD)
set_root() {
    kubectl -n "$NS" create secret generic minio-root-creds \
        --from-literal=MINIO_ROOT_USER="$1" --from-literal=MINIO_ROOT_PASSWORD="$2" \
        --dry-run=client -o yaml \
      | kubectl label --local -f - app.kubernetes.io/part-of=minio -o yaml \
      | kubectl annotate --local -f - rotation/rotated-at="$(date -u +%FT%TZ)" -o yaml \
      | kubectl apply -f - >/dev/null
    restart minio
}
# Inside the if, a failed restart falls through to the rollback instead of aborting the script
if set_root "adm$(rand 'a-z0-9' 13)" "$(rand 'A-Za-z0-9' 40)" && mc_root 'mc ls l >/dev/null'; then
    log "root login rotated and verified (old console sessions are invalidated)"
else
    log "ERROR: new root login failed, restoring previous root login"
    set_root "$OLD_RU" "$OLD_RP"
    exit 1
fi
log "rotation complete"
