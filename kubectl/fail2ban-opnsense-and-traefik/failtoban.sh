#install dependencies
apk add --no-cache git curl ca-certificates jq envsubst
pip install --no-cache-dir requests simplejson jinja2

#install kubectl
KUBECTL_VERSION="$(curl -fsSL https://dl.k8s.io/release/stable.txt)"
curl -fsSLo /usr/local/bin/kubectl "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/amd64/kubectl"
chmod +x /usr/local/bin/kubectl

#env substitution to create the kubeconfig.yaml file
envsubst < /kubeconfig.yaml.template > /kubeconfig.yaml
export KUBECONFIG=/kubeconfig.yaml

#get the traefik logs
echo "Current Traefik Logs (removing localhost, null, and filtering to 4xx http errors):"
echo "---------------------------------"
kubectl logs -n kube-system deployment/traefik --since=60m | jq -Rr '
    fromjson?
    | select(.ClientHost != null)
    | select(.ClientHost != "192.168.1.1")
    | select(.DownstreamStatus >= 400 and .DownstreamStatus < 500)
    | "\(.ClientHost)\t\(.RequestHost)\t\(.RequestMethod)\t\(.DownstreamStatus)"
'
echo "--------------------------------"

#create a list of IPs that have more than 4 4xx errors in the last 60 minutes
IP_LIST=$(kubectl logs -n kube-system deployment/traefik --since=60m | jq -Rr '
    fromjson?
    | select(.ClientHost != null)
    | select(.ClientHost != "192.168.1.1")
    | select(.DownstreamStatus >= 400 and .DownstreamStatus < 500)
    | "\(.ClientHost)"
' | awk '{count[$1]++} END {for (ip in count) if (count[ip] > 4) print ip}')
echo "IPs to ban:"
echo "---------------------------------"
echo "$IP_LIST"
echo "--------------------------------"

#pull the opnsense-fail2ban repo to get the scripts for adding IPs to the opnsense firewall
git clone https://github.com/zerwes/opnsense-fail2ban.git
cd opnsense-fail2ban    
pip install --no-cache-dir --break-system-packages -r requirements.txt jinja2

python3 - <<'PY'
import os
from pathlib import Path
from jinja2 import Environment, StrictUndefined

required = [
    "opnsense_api_host",
    "opnsense_api_key",
    "opnsense_api_secret",
    "opnsense_default_alias",
]

missing = [key for key in required if not os.environ.get(key)]

if missing:
    raise SystemExit(
        "Missing environment variables: " + ", ".join(missing)
    )

source = Path("opnsense-fail2ban.py").read_text()

template = Environment(
    undefined=StrictUndefined
).from_string(source)

rendered = template.render(**os.environ)

Path("opnsense-fail2ban.py").write_text(rendered)
PY

chmod +x opnsense-fail2ban.py


# ------------------------------------------
# Display existing OPNsense alias members
# ------------------------------------------
echo
echo "Existing OPNsense banned IPs:"
python3 opnsense-fail2ban.py -a list

# ------------------------------------------
# Ban offending IP addresses
# ------------------------------------------
if [[ -z "$IP_LIST" ]]; then
    echo "No IPs met the ban threshold."
    exit 0
fi

echo
echo "Adding IPs to OPNsense alias..."

printf '%s\n' "$IP_LIST" | while IFS= read -r ip; do
    [ -z "$ip" ] && continue
    echo "Banning $ip ..."
    python3 opnsense-fail2ban.py -a ban -i "$ip" -c -k
done

# ------------------------------------------
# Display updated OPNsense alias
# ------------------------------------------
echo
echo "Updated OPNsense banned IPs:"
python3 opnsense-fail2ban.py -a list