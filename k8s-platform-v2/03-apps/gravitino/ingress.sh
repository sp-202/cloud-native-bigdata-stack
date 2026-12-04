#!/usr/bin/env bash
# HTTPS ingress for the Gravitino web UI (built into the server, port 8090):
#   https://gravitino.172.30.1.145.sslip.io
# Two layers on Traefik: admin IP only, then the platform login page (oauth2-proxy, ui-auth/, one
# session cookie for all platform UIs). After that, Gravitino's own login page asks for the
# Gravitino user name (access control, values.yaml): type admin.
# Login page user admin, password: secret gravitino/gravitino-ui-login.
# The Iceberg REST port (9001) stays cluster-internal.
# The admin IP allowlist is copied from default/admin-ip-only (read-only on prod), because Traefik
# only resolves middlewares in the ingress's own namespace.
set -euo pipefail
cd "$(dirname "$0")"

ranges=$(kubectl -n default get middleware.traefik.io admin-ip-only \
  -o jsonpath='{.spec.ipAllowList.sourceRange}')
[[ -n "$ranges" ]] || { echo "default/admin-ip-only has no sourceRange" >&2; exit 1; }

../ui-auth/install.sh gravitino

HOST=gravitino.172.30.1.145.sslip.io
kubectl apply -f - <<EOF
apiVersion: traefik.io/v1alpha1
kind: Middleware
metadata:
  name: admin-ip-only
  namespace: gravitino
spec:
  ipAllowList:
    sourceRange: ${ranges}
---
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: gravitino
  namespace: gravitino
  annotations:
    # Same as prod ingresses: HTTP is redirected to HTTPS by Traefik (traefik-config.yaml), and HTTPS
    # uses the platform wildcard cert *.<domain> (TLSStore default, 04-configs/platform-tls.sh).
    traefik.ingress.kubernetes.io/router.entrypoints: web,websecure
    traefik.ingress.kubernetes.io/router.middlewares: gravitino-admin-ip-only@kubernetescrd,gravitino-ui-auth@kubernetescrd
spec:
  ingressClassName: traefik
  rules:
    - host: ${HOST}
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: gravitino
                port:
                  number: 8090
---
# Login form POST (/oauth2/sign_in) and sign-out go to oauth2-proxy itself (admin IP only).
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: gravitino-oauth2
  namespace: gravitino
  annotations:
    traefik.ingress.kubernetes.io/router.entrypoints: web,websecure
    traefik.ingress.kubernetes.io/router.middlewares: gravitino-admin-ip-only@kubernetescrd
spec:
  ingressClassName: traefik
  rules:
    - host: ${HOST}
      http:
        paths:
          - path: /oauth2
            pathType: Prefix
            backend:
              service:
                name: oauth2-proxy
                port:
                  number: 80
EOF
# The old browser pop-up (basicAuth) clashed with Gravitino's own login header.
kubectl -n gravitino delete middleware.traefik.io ui-basic-auth --ignore-not-found
