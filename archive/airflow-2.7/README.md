# Airflow 2.7.1 (retired 2026-11-26)

Replaced by Airflow 3.4 (Helm chart, namespace `airflow`): see `k8s-platform-v2/03-apps/deploy-airflow.sh`.
Its metadata DB `airflow` (PostgreSQL 17, `postgres.default`) is kept as a rollback copy; Airflow 3 uses `airflow3`.
