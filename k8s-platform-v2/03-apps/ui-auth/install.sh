#!/usr/bin/env bash
# Installs the login page (oauth2-proxy, values.yaml) into one namespace and its Traefik pieces:
#   ./ui-auth/install.sh <namespace>
# Secrets (never printed):
#   gravitino/ui-auth           client-id/client-secret placeholders + cookie-secret (random),
#                               the master copy; copied to the other namespaces
#   <ns>/ui-auth-htpasswd       users.txt = gravitino/gravitino-ui-htpasswd (user admin, bcrypt)
# Traefik (in <ns>):
#   Middleware ui-auth          forwardAuth -> oauth2-proxy (session cookie, else the login form)
# The ingress scripts add the /oauth2 path (login form POST, callback) next to each UI host.
set -euo pipefail
cd "$(dirname "$0")"
ns=${1:?usage: install.sh <namespace>}
CHART_VERSION=10.7.4   # oauth2-proxy 7.15.6

copy_secret() {  # copy_secret <from-ns> <name> <to-ns> <new-name> [<from-key> <to-key>]
  kubectl -n "$1" get secret "$2" -o json | python3 -c '
import json,sys
s=json.load(sys.stdin); d=s["data"]
if len(sys.argv)>3: d={sys.argv[4]: d[sys.argv[3]]}
print(json.dumps({"apiVersion":"v1","kind":"Secret","type":"Opaque","metadata":{"name":sys.argv[2],"namespace":sys.argv[1]},"data":d}))' \
    "$3" "$4" ${5:+"$5" "$6"} | kubectl apply -f - >/dev/null
}

if ! kubectl -n gravitino get secret ui-auth >/dev/null 2>&1; then
  printf 'client-id=platform-ui\nclient-secret=unused\ncookie-secret=%s\n' "$(openssl rand -hex 16)" \
    | kubectl -n gravitino create secret generic ui-auth --from-env-file=/dev/stdin >/dev/null
  echo "secret gravitino/ui-auth created"
fi
[[ "$ns" == gravitino ]] || copy_secret gravitino ui-auth "$ns" ui-auth
copy_secret gravitino gravitino-ui-htpasswd "$ns" ui-auth-htpasswd users users.txt
kubectl -n "$ns" create configmap ui-auth-templates --from-file=sign_in.html \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null

helm repo add oauth2-proxy https://oauth2-proxy.github.io/manifests >/dev/null 2>&1 || true
helm repo update oauth2-proxy >/dev/null
helm upgrade --install oauth2-proxy oauth2-proxy/oauth2-proxy --version "$CHART_VERSION" \
  -n "$ns" -f values.yaml --wait --timeout 5m >/dev/null
# Pick up changed secrets/templates.
kubectl -n "$ns" rollout restart deployment/oauth2-proxy >/dev/null
kubectl -n "$ns" rollout status deployment/oauth2-proxy --timeout=120s >/dev/null

kubectl apply -f - >/dev/null <<YAML
apiVersion: traefik.io/v1alpha1
kind: Middleware
metadata:
  name: ui-auth
  namespace: ${ns}
spec:
  forwardAuth:
    address: http://oauth2-proxy.${ns}.svc.cluster.local/
    trustForwardHeader: true
    # Send only the session cookie (and Accept) to the check. Without this, any Authorization
    # header (Gravitino UI's own login, or browser-cached Basic credentials) is checked against
    # the bcrypt htpasswd on EVERY request: ~1 s CPU each, pages took over a minute.
    # The header itself still reaches the backend unchanged.
    authRequestHeaders:
      - Cookie
      - Accept
YAML
echo "login page (oauth2-proxy) ready in namespace $ns"
