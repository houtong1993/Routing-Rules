"""Hash the Git index so failed groups cannot leak candidates into the manifest."""
from hashlib import sha256
from pathlib import Path
from subprocess import check_output

names = ("Ad_domains", "Ad_ips", "China_domains", "Global_domains",
         "Global_HK_domains", "Global_NoHK_domains", "OpenAI_domains")
lines = []
for name in names:
    filename = name + ".srs"
    data = check_output(["git", "show", ":srs/" + filename])
    if not data.startswith(b"SRS"):
        raise SystemExit("Invalid SRS header: " + filename)
    lines.append(f"{sha256(data).hexdigest()}  {filename}\n")
Path("srs/SHA256SUMS").write_bytes("".join(lines).encode("ascii"))
