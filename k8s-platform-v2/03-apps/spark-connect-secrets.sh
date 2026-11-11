#!/bin/bash
# =============================================================================
# Spark Connect access credentials (namespace "default"). Never overwrites.
# =============================================================================
#   spark-connect-token  token          Pre-shared token the server requires (spark.connect.authenticate.token).
#                                        Clients send it as ";token=..." and must use TLS (PySpark enforces this).
#   spark-connect-ca     tls.crt/key    Private CA that signs the server certificate (key never leaves the cluster)
#   spark-connect-tls    tls.crt/key    Server certificate for spark-connect.<domain>, used by Traefik
#   ConfigMap spark-connect-ca-cert      ca.crt only (public): what clients trust, e.g.
#                                        GRPC_DEFAULT_SSL_ROOTS_FILE_PATH=/path/spark-connect-ca.crt
# Usage: INGRESS_DOMAIN=<domain> spark-connect-secrets.sh
# =============================================================================

set -e
NS=default
HOST="spark-connect.${INGRESS_DOMAIN:?INGRESS_DOMAIN is required}"
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT

missing() { ! kubectl -n $NS get "$1" "$2" >/dev/null 2>&1; }

if missing secret spark-connect-token; then
    echo "🔑 Creating secret spark-connect-token..."
    kubectl -n $NS create secret generic spark-connect-token \
        --from-literal=token="$(openssl rand -base64 96 | tr -dc 'A-Za-z0-9' | head -c 48)"
fi

if missing secret spark-connect-ca; then
    echo "🔑 Creating private CA spark-connect-ca (10 years)..."
    openssl req -x509 -newkey rsa:4096 -nodes -sha256 -days 3650 \
        -keyout "$WORK/ca.key" -out "$WORK/ca.crt" -subj "/CN=spark-connect-ca" \
        -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign,cRLSign" 2>/dev/null
    kubectl -n $NS create secret tls spark-connect-ca --cert="$WORK/ca.crt" --key="$WORK/ca.key"
fi

if missing configmap spark-connect-ca-cert; then
    kubectl -n $NS get secret spark-connect-ca -o jsonpath='{.data.tls\.crt}' | base64 -d > "$WORK/ca.crt"
    kubectl -n $NS create configmap spark-connect-ca-cert --from-file=ca.crt="$WORK/ca.crt"
fi

if missing secret spark-connect-tls; then
    echo "🔑 Issuing server certificate for $HOST (397 days)..."
    kubectl -n $NS get secret spark-connect-ca -o jsonpath='{.data.tls\.crt}' | base64 -d > "$WORK/ca.crt"
    kubectl -n $NS get secret spark-connect-ca -o jsonpath='{.data.tls\.key}' | base64 -d > "$WORK/ca.key"
    openssl req -newkey rsa:2048 -nodes -sha256 -keyout "$WORK/tls.key" -out "$WORK/tls.csr" \
        -subj "/CN=$HOST" 2>/dev/null
    printf 'subjectAltName=DNS:%s\nextendedKeyUsage=serverAuth\nkeyUsage=critical,digitalSignature,keyEncipherment\n' "$HOST" > "$WORK/ext"
    openssl x509 -req -in "$WORK/tls.csr" -CA "$WORK/ca.crt" -CAkey "$WORK/ca.key" -CAcreateserial \
        -days 397 -sha256 -extfile "$WORK/ext" -out "$WORK/tls.crt" 2>/dev/null
    kubectl -n $NS create secret tls spark-connect-tls --cert="$WORK/tls.crt" --key="$WORK/tls.key"
fi
