#!/usr/bin/env bash
# Retire the old Spark 4.0.1 stack in namespace default (done 2026-12-04). Production Spark is
# Spark 4.2.1 (deploy-spark.sh): Connect + History Server in namespace spark, Airflow jobs in
# namespace spark-jobs (airflow-dags: dags/spark_lakehouse_template.yaml), catalog lakehouse (Gravitino).
# The old manifests are in archive/spark-4.0.1/ (no longer in 03-apps/kustomization.yaml).
#
# - Spark Connect server, History Server and spark-operator are SCALED TO 0, not deleted, so they can
#   come back with one command (rollback below). Their Services/ConfigMaps stay.
# - Their ingresses are removed: the host names spark.<domain>, spark-history.<domain> and
#   spark-connect.<domain> now belong to the new stack (spark/ui-ingress.sh). Run this BEFORE
#   ui-ingress.sh, or Traefik sees two ingresses for one host.
# - KEPT: the Hive metastore and the old Delta tables (read-only). StarRocks catalogs delta_test /
#   nav_delta_catalog and the not-yet-migrated schemas (purchase_*, dppr_*, dbt_models, ...) need them.
# - Leftover pods of the old stack (Completed executors) are deleted.
#
# Rollback:
#   kubectl -n default scale deploy spark-connect-server spark-history-server spark-operator --replicas=1
#   kubectl apply -f ../../archive/spark-4.0.1/spark-connect-ingress.yaml   # + spark.<domain> / spark-history.<domain>
#   (and delete the namespace-spark ingresses with those hosts first)
set -euo pipefail

kubectl -n default scale deployment spark-connect-server spark-history-server spark-operator --replicas=0
kubectl -n default delete ingress spark-connect spark-history-ingress spark-ui-ingress --ignore-not-found
# Completed executor pods left by the old Connect server
kubectl -n default delete pod -l spark-role=executor --field-selector=status.phase!=Running --ignore-not-found
kubectl -n default get deploy spark-connect-server spark-history-server spark-operator
