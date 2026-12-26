"""Build Classical rule sets without changing downstream routing policy."""
from collections import Counter
from datetime import datetime, timedelta, timezone
from ipaddress import ip_network
from pathlib import Path
from urllib.error import HTTPError
from urllib.request import urlopen
import re
import sys
import yaml

ROOT = Path(__file__).resolve().parents[1]
TYPES = ("DOMAIN", "DOMAIN-SUFFIX", "DOMAIN-KEYWORD", "DOMAIN-REGEX",
         "IP-CIDR", "IP-CIDR6", "IP-ASN", "PROCESS-NAME", "USER-AGENT")


def parse(text, fmt):
    if re.search(r"<(?:!doctype\s+html|html\b)", text, re.I):
        raise ValueError("HTML response")
    if fmt == "yaml":
        doc = yaml.safe_load(text)
        if not isinstance(doc, dict) or set(doc) != {"payload"}:
            raise ValueError("expected payload")
        rows = doc["payload"]
    elif fmt in ("list", "conf"):
        rows = [s.strip() for s in text.splitlines()
                if s.strip() and not s.lstrip().startswith("#")]
    else:
        raise ValueError("unknown format")
    if not isinstance(rows, list) or not rows:
        raise ValueError("empty or invalid payload")
    for i, row in enumerate(rows, 1):
        if not isinstance(row, str) or not row.isprintable():
            raise ValueError(f"invalid row {i}")
        kind, _, value = row.partition(",")
        if kind not in TYPES or not value or value.strip() != value:
            raise ValueError(f"invalid rule {i}")
        if kind == "IP-ASN":
            if not re.fullmatch(r"[0-9]{1,10}(?:,no-resolve)?", value) or not 0 < int(value.split(",")[0]) < 2**32:
                raise ValueError(f"invalid ASN {i}")
        elif kind.startswith("IP-"):
            net, sep, opt = value.partition(",")
            if sep + opt not in ("", ",no-resolve") or "/" not in net:
                raise ValueError(f"invalid CIDR options {i}")
            if ip_network(net).version != (6 if kind.endswith("6") else 4):
                raise ValueError(f"wrong IP family {i}")
        elif kind == "DOMAIN-REGEX":
            re.compile(value)
        elif "," in value or (kind.startswith("DOMAIN") and re.search(r"\s", value)):
            raise ValueError(f"invalid argument {i}")
        elif kind in ("DOMAIN", "DOMAIN-SUFFIX") and not all(
            re.fullmatch(r"[\w-]{1,63}", label) for label in value.split(".")
        ):
            raise ValueError(f"invalid domain {i}")
    return rows


def download(url):
    if not url.startswith("https://"):
        raise ValueError("HTTPS required")
    try:
        return read_response(url)
    except HTTPError as error:
        match = re.fullmatch(r"https://raw\.githubusercontent\.com/([\w.-]+/[\w.-]+)/(main|master)/([^?#]+)", url)
        if error.code not in (502, 503, 504) or not match:
            raise
        repo, branch, path = match.groups()
        mirror = f"https://cdn.jsdelivr.net/gh/{repo}@{branch}/{path}"
        print("Raw unavailable", error.code, "trying", mirror)
        return read_response(mirror)


def read_response(url):
    with urlopen(url, timeout=30) as response:
        if response.status != 200 or response.headers.get_content_type() == "text/html":
            raise ValueError("unexpected response")
        return response.read().decode("utf-8-sig")


def collect(config, fetch):
    rules, names = [], []
    for src in config["sources"]:
        if src["enabled"] is False:
            continue
        if src["enabled"] is not True:
            raise ValueError("enabled must be boolean")
        for endpoint in src["urls"]:
            url = endpoint["url"]
            try:
                rows = parse(fetch(url), endpoint["format"])
            except (OSError, ValueError, yaml.YAMLError, re.error) as error:
                print("Rejected", url, str(error)[:150])
                continue
            print("Using", url, len(rows))
            names.append(src["name"])
            rules.extend(rows)
            break
        else:
            raise ValueError(f"no valid address for {src['name']}")
    if not rules:
        raise ValueError("no active sources")
    return rules, names


def publish(folder, description, rules, names):
    path = folder / (folder.name + ".yaml")
    rules = sorted(set(rules), key=lambda r: (TYPES.index(r.partition(",")[0]), r))
    counts = Counter(r.partition(",")[0] for r in rules)
    previous = path.read_text(encoding="utf8") if path.exists() else ""
    stamp = datetime.now(timezone(timedelta(hours=8))).isoformat(timespec="seconds")
    old = re.search(r"^# UPDATED: (.+)$", previous, re.M)
    if old and yaml.safe_load(previous)["payload"] == rules:
        stamp = old[1]
    lines = [f"# NAME: {folder.name}", f"# DESCRIPTION: {description}",
             f"# UPDATED: {stamp}", "# SOURCES:"]
    lines.extend(f"#   - {n}" for n in dict.fromkeys(names))
    lines.extend(f"# {k}: {v}" for k, v in counts.items())
    lines.extend([f"# TOTAL: {len(rules)}", "payload:"])
    lines.extend("  - " + r for r in rules)
    content = "\n".join(lines) + "\n"
    if parse(content, "yaml") != rules:
        raise ValueError("YAML round-trip mismatch")
    if previous != content:
        tmp = path.with_suffix(".tmp")
        tmp.write_text(content, encoding="utf8", newline="\n")
        tmp.replace(path)
    return rules, names


def build(root=ROOT, fetch=download):
    services = {}
    failed = []
    for kind, filename in (("services", "sources.yaml"), ("groups", "members.yaml")):
        for path in sorted((root / kind).glob("*/" + filename)):
            folder = path.parent
            try:
                config = yaml.safe_load(path.read_text(encoding="utf8"))
                if kind == "services":
                    data = collect(config, fetch)
                else:
                    members = config["members"]
                    if not isinstance(members, list) or not members:
                        raise ValueError("empty group")
                    data = [[v for m in members for v in services[m][j]] for j in (0, 1)]
                result = publish(folder, config["description"], *data)
                if kind == "services":
                    services[folder.name] = result
            except Exception as error:
                print("Skipped", folder, error, file=sys.stderr)
                failed.append(folder.name)
    return failed


if __name__ == "__main__":
    sys.exit(1 if build() else 0)
