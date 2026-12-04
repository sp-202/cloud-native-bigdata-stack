#!/usr/bin/env bash
# Runs one PySpark script as a Spark 4.2.1 batch job in namespace spark-jobs WITHOUT Airflow (manual
# re-runs, backfills, tests), follows its log and cleans up. The script is shipped in a ConfigMap.
# Scheduled runs go through Airflow (airflow-dags: dags/spark_lakehouse_template.yaml), same namespace.
#   ./run-batch.sh <script.py> [name] [min_exec] [max_exec] [executor_memory] [overhead]
#   e.g. ./run-batch.sh ~/airflow-dags/scripts-airflow/ingest_nav_data_raw.py nav-raw-data
# Defaults: 1 executor, 2g + 512m. On success the Job, its ConfigMap and executors are deleted;
# a failed Job is kept 1 h for its log.
# Cores and driver size via env (defaults = the small size every job uses):
#   EXEC_CORES=1 EXEC_CPU_REQ=1 DRIVER_CORES=1 DRIVER_CPU_REQ=500m DRIVER_MEM=1g DRIVER_POD_MEM=1536Mi
# Large run (inventory): driver 2 cores / 4Gi, 2 executors x 2 cores / 6Gi, 1 core requested each:
#   EXEC_CORES=2 DRIVER_CORES=2 DRIVER_CPU_REQ=1 DRIVER_MEM=3g DRIVER_POD_MEM=4Gi \
#     ./run-batch.sh inventory_price_stock_medallion.py inventory 2 2 5g 1g
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
script=${1:?usage: run-batch.sh <script.py> [name] [min_exec] [max_exec] [executor_memory] [overhead]}
base=${2:-$(basename "$script" .py | tr '_' '-')}
name="${base:0:30}-$(date -u +%Y%m%d-%H%M%S)"
min_exec=${3:-1}; max_exec=${4:-1}; exec_mem=${5:-2g}; overhead=${6:-512m}
exec_cores=${EXEC_CORES:-1}; exec_cpu_req=${EXEC_CPU_REQ:-1}
driver_cores=${DRIVER_CORES:-1}; driver_cpu_req=${DRIVER_CPU_REQ:-500m}
driver_mem=${DRIVER_MEM:-1g}; driver_pod_mem=${DRIVER_POD_MEM:-1536Mi}

kubectl -n spark-jobs create configmap "$name" --from-file="$(basename "$script")=$script" >/dev/null
sed -e "s|__NAME__|$name|g" -e "s|__SCRIPT__|$(basename "$script")|g" \
    -e "s|__MIN_EXEC__|$min_exec|g" -e "s|__MAX_EXEC__|$max_exec|g" \
    -e "s|__EXEC_MEM__|$exec_mem|g" -e "s|__EXEC_OVERHEAD__|$overhead|g" \
    -e "s|__EXEC_CORES__|$exec_cores|g" -e "s|__EXEC_CPU_REQ__|$exec_cpu_req|g" \
    -e "s|__DRIVER_CORES__|$driver_cores|g" -e "s|__DRIVER_CPU_REQ__|$driver_cpu_req|g" \
    -e "s|__DRIVER_MEM__|$driver_mem|g" -e "s|__DRIVER_POD_MEM__|$driver_pod_mem|g" \
    "$here/batch-job.yaml" | kubectl apply -f - >/dev/null
echo "batch job $name started (driver $driver_cores cores / $driver_pod_mem; executors $min_exec..$max_exec x $exec_cores cores, $exec_mem + $overhead)"

kubectl -n spark-jobs wait --for=condition=ready pod -l job-name="$name" --timeout=900s >/dev/null || true
kubectl -n spark-jobs logs -f "job/$name" | grep -vE " INFO |^\s*$|NativeCodeLoader|incubator" || true

if kubectl -n spark-jobs wait --for=condition=complete "job/$name" --timeout=30s >/dev/null 2>&1; then
  echo "RESULT: SUCCESS ($name)"
  kubectl -n spark-jobs delete job "$name" --wait=false >/dev/null
  kubectl -n spark-jobs delete configmap "$name" >/dev/null
else
  echo "RESULT: FAILED ($name); log: kubectl -n spark-jobs logs job/$name"
  exit 1
fi
