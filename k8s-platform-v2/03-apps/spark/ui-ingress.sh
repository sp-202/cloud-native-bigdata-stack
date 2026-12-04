#!/usr/bin/env bash
# HTTPS ingresses of production Spark (namespace spark), same pattern as the rest of the platform
# (Traefik, platform wildcard cert, HTTP -> HTTPS redirect).
#   https://spark.172.30.1.145.sslip.io          live UI of the Spark Connect server (4040)
#   https://spark-history.172.30.1.145.sslip.io  Spark History Server
# Both locked twice: admin IP only, then the platform login page (oauth2-proxy, ui-auth/; the session
# cookie is shared with Gravitino, so one login covers all). Login: user admin, password:
#   kubectl -n gravitino get secret gravitino-ui-login -o jsonpath='{.data.password}' | base64 -d; echo
#   spark-connect.172.30.1.145.sslip.io:443      Spark Connect gRPC (TLS cert from secret
#                                                spark-connect-tls, private CA spark-connect-ca);
#                                                every client must send the token (spark-connect-token)
# These host names belonged to the old Spark 4.0.1 stack in default (retire-old-spark.sh).
set -euo pipefail
cd "$(dirname "$0")"

ranges=$(kubectl -n default get middleware.traefik.io admin-ip-only \
  -o jsonpath='{.spec.ipAllowList.sourceRange}')
[[ -n "$ranges" ]] || { echo "default/admin-ip-only has no sourceRange" >&2; exit 1; }

../ui-auth/install.sh spark

ingress() {  # ingress <name> <host> <service> <port>
  cat <<EOF
---
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: $1
  namespace: spark
  annotations:
    traefik.ingress.kubernetes.io/router.entrypoints: web,websecure
    traefik.ingress.kubernetes.io/router.middlewares: spark-admin-ip-only@kubernetescrd,spark-ui-auth@kubernetescrd
spec:
  ingressClassName: traefik
  rules:
    - host: $2
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: $3
                port:
                  number: $4
---
# Login form POST (/oauth2/sign_in) and sign-out go to oauth2-proxy itself (admin IP only).
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: $1-oauth2
  namespace: spark
  annotations:
    traefik.ingress.kubernetes.io/router.entrypoints: web,websecure
    traefik.ingress.kubernetes.io/router.middlewares: spark-admin-ip-only@kubernetescrd
spec:
  ingressClassName: traefik
  rules:
    - host: $2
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
}

kubectl apply -f - <<EOF
apiVersion: traefik.io/v1alpha1
kind: Middleware
metadata:
  name: admin-ip-only
  namespace: spark
spec:
  ipAllowList:
    sourceRange: ${ranges}
$(ingress spark-ui spark.172.30.1.145.sslip.io spark-connect 4040)
$(ingress spark-history spark-history.172.30.1.145.sslip.io spark-history 18080)
---
# Spark Connect gRPC from outside: TLS at Traefik, h2c to the server (Service spark-connect-grpc).
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: spark-connect
  namespace: spark
  annotations:
    traefik.ingress.kubernetes.io/router.entrypoints: websecure
    traefik.ingress.kubernetes.io/router.tls: "true"
spec:
  ingressClassName: traefik
  tls:
    - hosts: [spark-connect.172.30.1.145.sslip.io]
      secretName: spark-connect-tls
  rules:
    - host: spark-connect.172.30.1.145.sslip.io
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: spark-connect-grpc
                port:
                  name: grpc
EOF
