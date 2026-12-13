# ------------------------------------------------------------------
# threatfeeds: download threat-intel IP feeds and MIRROR them into a
# dedicated OPNsense firewall alias 
#
# ------------------------------------------------------------------
apk add --no-cache curl ca-certificates
pip install --no-cache-dir requests

for var in opnsense_api_host opnsense_api_key opnsense_api_secret opnsense_feed_alias; do
    eval "val=\$$var"
    [ -n "$val" ] || { echo "Missing required env var: $var (see kustomization.yaml comments)"; exit 1; }
done

# Space-separated list of feed URLs. Plain lists (one IP per line),
# CSVs and Spamhaus DROP-style CIDR lists all work - the parser pulls
# IPv4/CIDR entries out of any non-comment line.
# abuse.ch authenticated exports (since 2026-10-21 most exports need a
# free Auth-Key from https://auth.abuse.ch) go in as URLs with the
# {ABUSE_CH_API_KEY} placeholder - it is substituted with the value of
# the abuse_ch_api_key env var below, so the key itself never has to be
# pasted into FEED_URLS and the logs print it masked:
#   https://threatfox-api.abuse.ch/v2/files/exports/{ABUSE_CH_API_KEY}/recent.csv
#   https://urlhaus-api.abuse.ch/v2/files/exports/{ABUSE_CH_API_KEY}/recent.csv
# (ThreatFox recent.csv = ip:port C2 rows; ports are ignored, the IP is
# banned. full.csv.zip is a ZIP archive this script cannot parse - and
# abuse.ch caps "full" export bytes per day anyway.)
# Spamhaus DROP (no key needed, coarse netblocks) can be added as:
#   https://www.spamhaus.org/drop/drop.txt
FEED_URLS="${FEED_URLS:-https://feodotracker.abuse.ch/downloads/ipblocklist.txt}"
FEED_DIR="${FEED_DIR:-/feeds}"
MAX_SYNC_ENTRIES="${MAX_SYNC_ENTRIES:-5000}"
export FEED_DIR MAX_SYNC_ENTRIES
echo "threatfeeds.sh build: bulk-util-parallel-2026-12-13c"

# substitute the abuse.ch key into feed URLs (keys are URL-safe tokens,
# so | as sed delimiter is safe) and refuse to run half-configured
if printf '%s' "$FEED_URLS" | grep -q 'ABUSE_CH_API_KEY'; then
    if [ -z "$abuse_ch_api_key" ]; then
        echo "ERROR: FEED_URLS uses the {ABUSE_CH_API_KEY} placeholder but env var abuse_ch_api_key is not set."
        exit 1
    fi
    FEED_URLS=$(printf '%s' "$FEED_URLS" | sed "s|{ABUSE_CH_API_KEY}|$abuse_ch_api_key|g")
fi

# never print an authenticated export URL unmasked
mask_url() { printf '%s' "$1" | sed 's|\(exports/\)[^/][^/]*|\1REDACTED|'; }

rm -rf "$FEED_DIR"
mkdir -p "$FEED_DIR"
ok=0
i=0
for url in $FEED_URLS; do
    i=$((i+1))
    echo "fetching: $(mask_url "$url")"
    printf '%d\t%s\n' "$i" "$(mask_url "$url")" >> "$FEED_DIR/manifest"
    if curl -fsSL --max-time 120 -o "$FEED_DIR/feed_$i" "$url"; then
        ok=$((ok+1))
    else
        echo "WARNING: feed fetch failed, skipping: $(mask_url "$url")"
    fi
done
if [ "$ok" -eq 0 ]; then
    echo "ERROR: every feed failed to download - existing bans untouched."
    exit 1
fi

python3 - <<'PY'
from concurrent.futures import ThreadPoolExecutor, as_completed
import glob
import ipaddress
import os
import re
import sys
import time

import requests

host = os.environ["opnsense_api_host"]
key = os.environ["opnsense_api_key"]
secret = os.environ["opnsense_api_secret"]
alias = os.environ["opnsense_feed_alias"]
max_entries = int(os.environ.get("MAX_SYNC_ENTRIES", "5000"))
dry_run = os.environ.get("DRY_RUN", "").lower() in ("1", "true", "yes")
log_entries = os.environ.get("LOG_ENTRIES", "").lower() in ("1", "true", "yes")
feed_dir = os.environ.get("FEED_DIR", "/feeds")

api = "https://%s/api" % host
auth = (key, secret)

IP_RE = re.compile(r"\b(?:\d{1,3}\.){3}\d{1,3}(?:/\d{1,2})?\b")


def usable_entry(text):
    """return the entry in CIDR form (x.x.x.x/32 for single IPs) if safe to ban.

    the alias must be of OPNsense type 'Network(s)' - it accepts single hosts
    as /32 and netblocks, and the API validates format against the alias type.
    """
    try:
        if "/" in text:
            net = ipaddress.IPv4Network(text, strict=False)
            # refuse absurdly broad blocks (128.0.0.0/1 etc.) that a corrupt
            # feed could otherwise use to blank half the internet
            if net.prefixlen < 8:
                return None
        else:
            net = ipaddress.IPv4Network("%s/32" % text)
    except ValueError:
        return None
    probe = net.network_address
    # never ban private, loopback, link-local, multicast, reserved or CGNAT
    # space. union of BOTH checks - neither alone is complete: is_global
    # misses 224.0.0.0/24 multicast, is_private misses 100.64.0.0/10 CGNAT
    if (not probe.is_global or probe.is_private or probe.is_loopback
            or probe.is_link_local or probe.is_multicast
            or probe.is_reserved or probe.is_unspecified):
        return None
    return str(net)


# ---------------- parse downloaded feeds ----------------
feed_names = {}
man = os.path.join(feed_dir, "manifest")
if os.path.exists(man):
    with open(man) as fh:
        for line in fh:
            idx, _, url = line.strip().partition("\t")
            if idx.isdigit():
                feed_names["feed_" + idx] = url
desired = set()
for path in sorted(glob.glob(os.path.join(feed_dir, "feed_*"))):
    entries = []
    with open(path, errors="replace") as fh:
        for line in fh:
            line = line.strip()
            if not line or line.startswith("#") or line.startswith(";"):
                continue
            for match in IP_RE.findall(line):
                entry = usable_entry(match)
                if entry:
                    desired.add(entry)
                    entries.append(entry)
    base = os.path.basename(path)
    uniq = sorted(set(entries))
    print("  %-8s %-55s -> %d IP hits (%d unique)" % (base, feed_names.get(base, "(url unknown)"), len(entries), len(uniq)))
    shown = uniq if log_entries else uniq[:10]
    for e in shown:
        print("      %s" % e)
    if len(uniq) > len(shown):
        print("      ... %d more (LOG_ENTRIES=1 lists all)" % (len(uniq) - len(shown)))

desired = sorted(desired)
print("unique feed entries: %d" % len(desired))
if not desired:
    sys.exit("ERROR: no usable IPs parsed from feeds - skipping sync, existing bans untouched.")
if len(desired) > max_entries:
    sys.exit(
        "ERROR: %d feed entries exceeds MAX_SYNC_ENTRIES=%d - refusing to sync "
        "(check FEED_URLS; full historical abuse.ch exports do not belong in a firewall alias)."
        % (len(desired), max_entries)
    )


def norm(entry):
    # OPNsense lists bare IPs as 'x.x.x.x/32' - normalise for comparison
    return entry[:-3] if entry.endswith("/32") else entry


# ---------------- locate alias ----------------
# NOTE: on this firewall (live probe 2026-12-13) alias/set is a no-op stub
# for content and the alias config content merely MIRRORS the running pf
# table - the real write path is alias_util, see the write section below.
r = requests.get("%s/firewall/alias/get" % api, auth=auth, timeout=30)
r.raise_for_status()


def walk_aliases(obj):
    # yield (uuid, meta) for alias model nodes, whatever envelope the API uses
    if isinstance(obj, dict):
        for key, val in obj.items():
            if isinstance(val, dict) and "name" in val and "type" in val:
                yield key, val
            else:
                for item in walk_aliases(val):
                    yield item


def unwrap_node(obj):
    # the single-item view alias/get/<uuid> wraps the node as {"alias": {...}}
    if isinstance(obj, dict) and isinstance(obj.get("alias"), dict):
        return obj["alias"]
    return obj


all_nodes = list(walk_aliases(r.json()))
matches = [(uid, m) for uid, m in all_nodes if m.get("name") == alias]
if not matches:
    sys.exit("ERROR: alias '%s' not found via API. aliases present: %s"
             % (alias, ", ".join(sorted({str(m.get("name")) for _, m in all_nodes})) or "(none)"))
if len(matches) > 1:
    sys.exit("ERROR: %d aliases are named '%s' - delete the duplicates first (API keeps one uuid)."
             % (len(matches), alias))
uuid, meta = matches[0]

def alias_node(obj):
    # find THIS alias's node whatever shape the answer has: single-item view
    # {"alias": {...}}, or (observed Dec 2026 on this firewall) alias/get/<uuid>
    # answering with the FULL list view {'geoip':..., 'aliases': {'alias': {uuid
    # : meta}}} - reading that as a single node yields no content and an
    # accepted set then falsely looks unpersisted ("read-back holds 0")
    n = unwrap_node(obj)
    if isinstance(n, dict) and ("name" in n or "content" in n):
        return n
    if isinstance(obj, dict):
        byuuid = obj.get("aliases", {})
        if isinstance(byuuid, dict):
            byuuid = byuuid.get("alias", {})
        if isinstance(byuuid, dict) and isinstance(byuuid.get(uuid), dict):
            return byuuid[uuid]
        for uid, m in walk_aliases(obj):
            if uid == uuid or m.get("name") == alias:
                return m
    return n

# The LIST view echoes OptionFields as full option maps
# {'network': {'value': 'Network(s)', 'selected': 1}, ...} - flatten to the
# selected key before echoing back in set() payloads (raw maps poison the
# write: the model answers {"result":"saved"} but maps nothing).
def sel(value):
    if isinstance(value, dict) and value and all(
            isinstance(v, dict) and "selected" in v for v in value.values()):
        for k, v in value.items():
            if v.get("selected"):
                return k
        return None
    return value

alias_type = sel(meta.get("type"))
if alias_type == "external":
    sys.exit("ERROR: alias '%s' is an external auto-updating alias - refusing to overwrite it." % alias)
# this API build reports the OptionFields KEY ('network'), not the UI label
# 'Network(s)' - accept both spellings, case-insensitively
if str(alias_type).strip().lower() not in ("network", "network(s)"):
    sys.exit("ERROR: alias '%s' has type '%s' - this table-mirror sync needs an alias of "
             "type 'Network(s)' (a 'Single host' alias rejects CIDRs/ranges with an "
             "HTTP 500 validation error)." % (alias, alias_type))
print("        raw alias node (list view): %s" % str(meta)[:500])

def content_lines(value):
    # alias/get serializes content as {"entry": [{"": "x"}]}, while the UI
    # (and set) work with plain newline-joined strings - handle both forms
    if value is None:
        return []
    if isinstance(value, str):
        items = value.splitlines()
    elif isinstance(value, dict):
        if "entry" in value:
            items = value["entry"]
        else:
            # newer builds serialize content as a keyed map:
            # {"1.2.3.4/32": {"value": "1.2.3.4/32", "selected": 1}}
            items = []
            for k, v in value.items():
                if isinstance(v, dict):
                    items.append(str(v.get("value") or k))
                else:
                    items.append(str(k))
    else:
        items = value
    out = []
    for it in items:
        if isinstance(it, dict):
            it = it.get("", next(iter(it.values()), ""))
        it = str(it).strip()
        if it:
            out.append(it)
    return out


# FULL node via alias/get/<uuid> - read-back of the config mirror only,
# for the BEFORE line and lag reporting (set is a no-op on this build)
try:
    node_full = alias_node(requests.get(
        "%s/firewall/alias/get/%s" % (api, uuid), auth=auth, timeout=30).json())
except Exception as exc:
    print("WARNING: alias/get/%s failed (%s) - using list-view node" % (uuid, exc))
    node_full = meta
current = content_lines(node_full.get("content"))
current_norm = {norm(e) for e in current}


def live_rows():
    # FULL running-table listing, paginated (the UI table pages by default);
    # pf shows bare IPv4 where the config stores x.x.x.x/32 - norm()
    # reconciles both spellings
    rows, page = [], 1
    while True:
        r = requests.get("%s/firewall/alias_util/list/%s" % (api, alias),
                         params={"current": page, "rowCount": 2000},
                         auth=auth, timeout=30)
        r.raise_for_status()
        d = r.json()
        got = [row["ip"] for row in d.get("rows", [])]
        rows.extend(got)
        if not got or len(rows) >= int(d.get("total", len(rows))):
            return rows
        page += 1


# Diff against the RUNNING pf table: on this build the table is the source
# of truth (alias config content merely mirrors it). The write section
# below pushes the diff with one flush + parallel single-value alias_util
# calls - alias_util cannot batch (array body HTTP 500s), so concurrency
# is the only bulk this API allows.
live_before = []
try:
    live_before = live_rows()
except Exception as exc:
    print("WARNING: could not read live table before sync: %s" % exc)
print("BEFORE  alias config holds: %d | live pf table holds: %d | feeds hold: %d"
      % (len(current), len(live_before), len(desired)))
print("        alias meta: type=%s enabled=%r updatefreq=%r"
      % (alias_type, meta.get("enabled"), meta.get("updatefreq")))

desired_norm = {norm(e) for e in desired}
live_norm = {norm(e) for e in live_before}
to_add = sorted(e for e in desired if norm(e) not in live_norm)
to_del = sorted(e for e in live_before if norm(e) not in desired_norm)
lag = sorted(current_norm - live_norm)
if lag:
    print("NOTE:   %d entries in alias config but NOT live (e.g.: %s)"
          % (len(lag), ", ".join(lag[:5])))
print("DIFF (live pf table): add %d, remove %d" % (len(to_add), len(to_del)))
for entry in (to_add if log_entries else to_add[:10]):
    print("  + %s" % entry)
for entry in (to_del if log_entries else to_del[:10]):
    print("  - %s" % entry)
if not log_entries and (len(to_add) > 10 or len(to_del) > 10):
    print("  ... (LOG_ENTRIES=1 lists full diff)")

if dry_run:
    print("DRY_RUN is set - no changes pushed.")
    sys.exit(0)

if not to_add and not to_del and not lag:
    # the diff is already taken against the live table; requiring the config
    # mirror to agree too means a lagging config gets repaired, not skipped
    print("alias already in sync (live table AND config match feeds) - nothing to do.")
    sys.exit(0)

if len(to_add) + len(to_del) > max_entries:
    sys.exit("ERROR: sync diff of %d changes exceeds MAX_SYNC_ENTRIES=%d - refusing to write"
             % (len(to_add) + len(to_del), max_entries))


# ---------------- write path: flush + parallel alias_util writes ----------------
# Live-probed 2026-12-13 on this firewall: alias/set answers "saved" to ANY
# body without persisting content, and config content merely mirrors the
# running pf table - alias_util add/delete (ONE value per call; the array
# body HTTP 500s) is the ONLY write path. "Bulk" here therefore means: one
# flush call in place of a pile of per-entry deletes, plus driving the
# single-value writes concurrently.
PARALLEL_WRITES = max(1, int(os.environ.get("PARALLEL_WRITES", "10")))
FLUSH_THRESHOLD = max(0, int(os.environ.get("FLUSH_THRESHOLD", "100")))


def util_write(endpoint, address):
    # ONE address per call (array form HTTP 500s on this build); one retry
    # absorbs the occasional configd hiccup under parallel load
    for attempt in (1, 2):
        try:
            r = requests.post("%s/firewall/alias_util/%s/%s" % (api, endpoint, alias),
                              json={"address": address}, auth=auth, timeout=30)
            if r.status_code < 400:
                return True
            err = "HTTP %s %s" % (r.status_code, r.text[:120])
        except Exception as exc:
            err = repr(exc)
        if attempt == 1:
            time.sleep(1)
    print("ERROR: alias_util %s %s -> %s" % (endpoint, address, err))
    return False


def parallel_write(entries, endpoint):
    # entries are one-per-call on this build; the worker pool is what turns
    # an hours-long serial grind into minutes
    if not entries:
        return 0
    total = len(entries)
    ok = 0
    with ThreadPoolExecutor(max_workers=PARALLEL_WRITES) as pool:
        futures = [pool.submit(util_write, endpoint, e) for e in entries]
        for i, fut in enumerate(as_completed(futures), 1):
            if fut.result():
                ok += 1
            if i % 1000 == 0 or i == total:
                print("  alias_util %s: %d/%d done (%d ok)" % (endpoint, i, total, ok))
    return ok


def table_flush():
    r = requests.post("%s/firewall/alias_util/flush/%s" % (api, alias),
                      auth=auth, timeout=120)
    print("alias_util flush -> HTTP %s %s" % (r.status_code, r.text[:120]))
    return r.status_code < 400


if FLUSH_THRESHOLD and len(to_del) >= FLUSH_THRESHOLD and table_flush():
    # one flush replaces len(to_del) per-entry deletes; the table is empty
    # now, so EVERY feed entry gets (re)added. A few seconds of partial
    # enforcement is the trade - set FLUSH_THRESHOLD=0 to disable.
    to_del = []
    to_add = list(desired)

ok_add = parallel_write(to_add, "add")
ok_del = parallel_write(to_del, "delete")
if ok_add < len(to_add) or ok_del < len(to_del):
    sys.exit("ERROR: alias_util writes failed (add %d/%d, delete %d/%d)"
             % (ok_add, len(to_add), ok_del, len(to_del)))

r = requests.post("%s/firewall/alias/reconfigure" % api, auth=auth, timeout=120)
print("alias reconfigure -> HTTP %s %s" % (r.status_code, r.text[:120]))
r = requests.post("%s/firewall/filter/apply" % api, auth=auth, timeout=120)
if r.status_code >= 400:
    sys.exit("ERROR: firewall apply failed -> HTTP %s %s (writes done but not active yet)"
             % (r.status_code, r.text[:500]))
print("filter apply -> HTTP %s %s" % (r.status_code, r.text[:120]))

# ---------------- verify live table matches feeds ----------------
def live_set():
    return {norm(e) for e in live_rows()}


live_after = set()
for _ in range(20):
    live_after = live_set()
    if live_after == desired_norm:
        break
    time.sleep(3)

if live_after != desired_norm:
    # writes landed straight into the table (it is the source of truth on
    # this build); anything still off - e.g. a concurrent reconfigure
    # raced us - gets re-pushed with the same parallel writer
    missing = sorted(desired_norm - live_after)
    extras = sorted(live_after - desired_norm)
    print("after apply: %d missing / %d extra vs feeds - re-pushing via alias_util"
          % (len(missing), len(extras)))
    parallel_write(missing, "add")
    parallel_write(extras, "delete")
    for _ in range(10):
        live_after = live_set()
        if live_after == desired_norm:
            break
        time.sleep(3)

missing = sorted(e for e in desired if norm(e) not in live_after)
extras = sorted(live_after - desired_norm)
if missing or extras:
    sys.exit("ERROR: live table mismatch after sync (live %d, feeds %d) missing=%s extra=%s"
             % (len(live_after), len(desired),
                ", ".join(missing[:10]) or "-", ", ".join(extras[:10]) or "-"))

try:
    cfg_after = len(content_lines(alias_node(requests.get(
        "%s/firewall/alias/get/%s" % (api, uuid), auth=auth, timeout=30).json()).get("content")))
except Exception as exc:
    print("NOTE: config read-back failed (cosmetic only): %s" % exc)
    cfg_after = -1
print("AFTER sync: alias config holds %d | live pf table holds %d | feeds hold %d"
      % (cfg_after, len(live_after), len(desired)))
print("alias '%s' fully in sync with feeds." % alias)
PY
