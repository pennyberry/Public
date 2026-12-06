kubectl patch ingress longhorn-ingress \
  -n longhorn-system \
  --type=json \
  -p='[{"op":"replace","path":"/spec/rules/0/http/paths/0/backend/service/port","value":{"name":"http"}}]'

  kubectl patch ingress longhorn-ingress-http  \
  -n longhorn-system \
  --type=json \
  -p='[{"op":"replace","path":"/spec/rules/0/http/paths/0/backend/service/port","value":{"name":"http"}}]'

  kubectl patch ingress longhorn-ingress \
  -n longhorn-system \
  --type=merge \
  -p '{
    "metadata": {
      "annotations": {
        "traefik.ingress.kubernetes.io/router.entrypoints": "websecure",
        "traefik.ingress.kubernetes.io/router.middlewares": "kube-system-ipallowlist-internal@kubernetescrd,kube-system-security-headers@kubernetescrd",
        "traefik.ingress.kubernetes.io/router.tls.certresolver": "myresolver"
      }
    }
  }'

  kubectl patch ingress longhorn-ingress-http \
  -n longhorn-system \
  --type=merge \
  -p '{
    "metadata": {
      "annotations": {
        "traefik.ingress.kubernetes.io/router.entrypoints": "web",
        "traefik.ingress.kubernetes.io/router.middlewares": "kube-system-ipallowlist-internal@kubernetescrd,kube-system-redirect-to-https@kubernetescrd"
      }
    }
  }'