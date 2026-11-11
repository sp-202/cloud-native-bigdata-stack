#!/bin/bash
# =============================================================================
# HTTPS for every <app>.<INGRESS_DOMAIN> host. Never overwrites an existing certificate.
# =============================================================================
# Issues a wildcard certificate *.<INGRESS_DOMAIN> signed by the platform's private CA
# (secret default/spark-connect-ca, created by 03-apps/spark-connect-secrets.sh) into
# secret kube-system/platform-wildcard-tls, and makes it Traefik's default certificate
# (TLSStore "default"). Browsers trust it once the CA is imported:
#   kubectl get configmap spark-connect-ca-cert -o jsonpath='{.data.ca\.crt}' > platform-ca.crt
# Renew (397 days, the browser maximum): delete the secret and re-run this script.
# Usage: INGRESS_DOMAIN=<domain> platform-tls.sh
# =============================================================================

set -e
DOMAIN="${INGRESS_DOMAIN:?INGRESS_DOMAIN is required}"
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT

if ! kubectl -n kube-system get secret platform-wildcard-tls >/dev/null 2>&1; then
    echo "🔑 Issuing wildcard certificate *.$DOMAIN (397 days)..."
    kubectl -n default get secret spark-connect-ca -o jsonpath='{.data.tls\.crt}' | base64 -d > "$WORK/ca.crt"
    kubectl -n default get secret spark-connect-ca -o jsonpath='{.data.tls\.key}' | base64 -d > "$WORK/ca.key"
    openssl req -newkey rsa:2048 -nodes -sha256 -keyout "$WORK/tls.key" -out "$WORK/tls.csr" \
        -subj "/CN=*.$DOMAIN" 2>/dev/null
    printf 'subjectAltName=DNS:*.%s,DNS:%s\nextendedKeyUsage=serverAuth\nkeyUsage=critical,digitalSignature,keyEncipherment\n' \
        "$DOMAIN" "$DOMAIN" > "$WORK/ext"
    openssl x509 -req -in "$WORK/tls.csr" -CA "$WORK/ca.crt" -CAkey "$WORK/ca.key" -CAcreateserial \
        -days 397 -sha256 -extfile "$WORK/ext" -out "$WORK/tls.crt" 2>/dev/null
    cat "$WORK/ca.crt" >> "$WORK/tls.crt"   # serve the chain so clients only need the CA
    kubectl -n kube-system create secret tls platform-wildcard-tls --cert="$WORK/tls.crt" --key="$WORK/tls.key"
fi

kubectl apply -f - <<EOF
apiVersion: traefik.io/v1alpha1
kind: TLSStore
metadata:
  name: default
  namespace: kube-system
spec:
  defaultCertificate:
    secretName: platform-wildcard-tls
EOF
