#!/bin/bash
# =============================================================================
# Ensure the database credential secrets exist. Never overwrites.
# =============================================================================
#   default/postgres-creds      password          Postgres superuser "postgres" (backup CronJob)
#   default/hive-db-creds       password          role "hive"     (Hive metastore, ${env.HIVE_DB_PASSWORD})
#   default/airflow-db-creds    password, sql_alchemy_conn        role "airflow"
#   default/airflow-fernet      fernet_key        Airflow encryption key for stored connections/variables
#   default/superset-db-creds   password          role "superset" (for Postgres initdb)
#   superset/superset-db        host, port, dbname, username, password (Superset operator), same password
#   default/grafana-admin-creds admin-user, admin-password   Grafana admin login
# Values are random and only used by initdb on an empty Postgres volume. For an existing
# database, change a role with ALTER ROLE and update its secret together (see SECURITY.md).
# =============================================================================

set -e
NS=default

rand() { openssl rand -base64 96 | tr -dc 'A-Za-z0-9' | head -c "${1:-32}"; }
missing() { ! kubectl -n "$1" get secret "$2" >/dev/null 2>&1; }

if missing $NS postgres-creds; then
    echo "🔑 Creating secret postgres-creds..."
    kubectl -n $NS create secret generic postgres-creds --from-literal=password="$(rand)"
fi
if missing $NS hive-db-creds; then
    echo "🔑 Creating secret hive-db-creds..."
    kubectl -n $NS create secret generic hive-db-creds --from-literal=password="$(rand)"
fi
if missing $NS airflow-db-creds; then
    echo "🔑 Creating secret airflow-db-creds..."
    P=$(rand)
    kubectl -n $NS create secret generic airflow-db-creds --from-literal=password="$P" \
        --from-literal=sql_alchemy_conn="postgresql+psycopg2://airflow:${P}@postgres.default.svc.cluster.local/airflow"
fi
if missing $NS airflow-fernet; then
    echo "🔑 Creating secret airflow-fernet..."
    # Fernet key: 32 random bytes, urlsafe base64
    kubectl -n $NS create secret generic airflow-fernet \
        --from-literal=fernet_key="$(openssl rand -base64 32 | tr '+/' '-_')"
fi
if missing $NS superset-db-creds; then
    echo "🔑 Creating secret superset-db-creds..."
    if ! missing superset superset-db; then
        P=$(kubectl -n superset get secret superset-db -o jsonpath='{.data.password}' | base64 -d)
    else
        P=$(rand)
    fi
    kubectl -n $NS create secret generic superset-db-creds --from-literal=password="$P"
fi
if missing superset superset-db; then
    echo "🔑 Creating secret superset/superset-db..."
    kubectl create namespace superset --dry-run=client -o yaml | kubectl apply -f - >/dev/null
    kubectl -n superset create secret generic superset-db \
        --from-literal=host=postgres.default.svc.cluster.local --from-literal=port=5432 \
        --from-literal=dbname=superset_v6 --from-literal=username=superset \
        --from-literal=password="$(kubectl -n $NS get secret superset-db-creds -o jsonpath='{.data.password}' | base64 -d)"
fi
if missing $NS grafana-admin-creds; then
    echo "🔑 Creating secret grafana-admin-creds..."
    kubectl -n $NS create secret generic grafana-admin-creds \
        --from-literal=admin-user=admin --from-literal=admin-password="$(rand)"
fi
