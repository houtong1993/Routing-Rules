"""Build public Geo SRS files from a single verified release. No client input."""
import hashlib, ipaddress, json, os, pathlib, re, subprocess, tempfile, time, urllib.request
from collections import defaultdict
P = pathlib.Path
SITE = "anthropic apple cn facebook geolocation-!cn google google-cn google-deepmind google-gemini google-play google-registry google-scholar google-trust-services googlefcm openai telegram tiktok".split()
IP = ["cn", "telegram"]
SB = os.environ.get("SINGBOX", "sing-box")
REPO = "Loyalsoldier/v2ray-rules-dat"

def download(url):
    for n in range(3):
        try:
            with urllib.request.urlopen(url, timeout=90) as response:
                return response.read()
        except OSError:
            if n == 2:
                raise
            time.sleep(3)

def varint(data, i):
    value = 0
    for shift in range(0, 70, 7):
        b = data[i]
        value |= (b & 127) << shift
        i += 1
        if b < 128:
            return value, i
    raise ValueError("invalid varint")

def fields(data):
    i = 0
    while i < len(data):
        key, i = varint(data, i)
        val, i = varint(data, i)
        if key & 7 == 2:
            end = i + val
            if end > len(data):
                raise ValueError("truncated protobuf")
            val, i = data[i:end], end
        elif key & 7:
            raise ValueError("unknown wire type")
        yield key >> 3, val

def convert(data, kind, wanted):
    result = {}
    for field, entry in fields(data):
        if field != 1:
            continue
        tag = next(v for k,v in fields(entry) if k == 1).decode().lower()
        if tag not in wanted:
            continue
        if tag in result:
            raise ValueError("duplicate " + tag)
        rule = defaultdict(set)
        for k, value in fields(entry):
            if kind == "geoip" and k == 3 and value:
                raise ValueError("inverse IP")
            if k != 2:
                continue
            item = dict(fields(value))
            if kind == "geosite":
                key = ["domain_keyword","domain_regex","domain_suffix","domain"][item.get(1,0)]
                text = item[2].decode()
            else:
                key = "ip_cidr"
                text = str(ipaddress.ip_network((item[1],item.get(2,0)),strict=False))
            if not text:
                raise ValueError("empty entry")
            rule[key].add(text)
        if not rule:
            raise ValueError("empty " + tag)
        result[tag] = {k:sorted(v) for k,v in sorted(rule.items())}
    if set(result) != set(wanted):
        raise ValueError(str(set(wanted)-set(result)))
    return result

def main(tmp):
    meta = json.loads(download(f"https://api.github.com/repos/{REPO}/releases/latest"))
    release = meta["tag_name"]
    if not re.fullmatch("[A-Za-z0-9._-]+",release):
        raise ValueError(release)
    print(release,flush=True)
    manifest = {"source":REPO,"release":release,"compiler":subprocess.check_output([SB,"version"],text=True).splitlines()[0],"inputs":{},"files":{}}
    for kind, tags in [("geoip",IP),("geosite",SITE)]:
        name = kind+".dat"
        url = f"https://github.com/{REPO}/releases/download/{release}/{name}"
        digest = download(url+".sha256sum").decode().split()[0]
        data = download(url)
        if hashlib.sha256(data).hexdigest() != digest:
            raise ValueError(name+" checksum")
        manifest["inputs"][name] = digest
        for tag,rule in convert(data,kind,tags).items():
            target = tmp/(kind+"-"+tag+".srs")
            src = tmp/"source.json"
            src.write_text(json.dumps({"version":2,"rules":[rule]}),encoding="utf8")
            subprocess.run([SB,"rule-set","compile",str(src),"-o",str(target)],check=True)
            subprocess.run([SB,"rule-set","decompile",str(target),"-o",str(tmp/"check.json")],check=True)
            if not json.loads((tmp/"check.json").read_bytes())["rules"]:
                raise ValueError(tag)
            manifest["files"][target.name] = {"sha256":hashlib.sha256(target.read_bytes()).hexdigest(),"entries":sum(map(len,rule.values()))}
            print(target.name,manifest["files"][target.name]["entries"],flush=True)
    for filename, sample in [("geosite-google-play","play.google.com"),("geoip-telegram","149.154.167.50"),("geosite-cn","baidu.com"),("geoip-cn","223.5.5.5")]:
        result = subprocess.run([SB,"rule-set","match","-f","binary",str(tmp/(filename+".srs")),sample],stdout=subprocess.PIPE,stderr=subprocess.STDOUT,check=True)
        if b"match rules." not in result.stdout:
            raise ValueError("sample failed: "+sample)
    dest = P("karing/geo")
    dest.mkdir(parents=True,exist_ok=True)
    for name in manifest["files"]:
        (dest/name).write_bytes((tmp/name).read_bytes())
    (dest/"manifest.json").write_bytes((json.dumps(manifest,indent=2,sort_keys=True)+"\n").encode())

if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as folder:
        main(P(folder))
