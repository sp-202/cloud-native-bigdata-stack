#!/usr/bin/env bash
# Runs the Spark 4.2.1 + Gravitino smoke test as a Job in namespace spark and prints its output.
#   05-tests/spark/run-smoke-test.sh          (catalog gravitino)
set -euo pipefail
cd "$(dirname "$0")"
kubectl -n spark delete job smoke-test --ignore-not-found --wait=true >/dev/null
kubectl -n spark create configmap smoke-test-script --from-file=smoke_test.py \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null
CATALOG=${CATALOG:-lakehouse}
echo "catalog under test: $CATALOG"
sed "s|\${CATALOG}|$CATALOG|" smoke-test-job.yaml | kubectl apply -f - >/dev/null
echo "smoke-test job started; following logs..."
kubectl -n spark wait --for=condition=ready pod -l job-name=smoke-test --timeout=300s >/dev/null || true
kubectl -n spark logs -f job/smoke-test
if kubectl -n spark wait --for=condition=complete job/smoke-test --timeout=30s >/dev/null; then
  echo "RESULT: PASS"
  # Passed: remove the finished pod. (A failed Job is kept for its logs.) Spark's executors leave
  # by themselves ~2 min after the last task (dynamic allocation idle + shuffle-tracking timeouts).
  kubectl -n spark delete job smoke-test --wait=false >/dev/null
else
  echo "RESULT: FAIL (job kept: kubectl -n spark logs job/smoke-test)"
  exit 1
fi
