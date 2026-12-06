# use this to figure out which IPs are using your services

kubectl logs -n kube-system deployment/traefik --since=5m |
jq -Rr '
  fromjson?
  | select(.ClientHost != null)
  | "\(.ClientHost)\t\(.RequestHost)\t\(.RequestMethod)\t\(.DownstreamStatus)"
'

#filter out certain hostnames

kubectl logs -n kube-system deployment/traefik --since=5m |
jq -Rr '
  fromjson?
  | select(.ClientHost != null)
  | select(.RequestHost != "jellyfin.joeberry.org")
  | "\(.ClientHost)\t\(.RequestHost)\t\(.RequestMethod)\t\(.DownstreamStatus)"
'