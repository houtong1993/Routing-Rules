"""Rebuild with python istoreos/package.py. Never include local device data."""
import hashlib
import io
from pathlib import Path
import tarfile

base = Path(__file__).resolve().parent
files = {}
for name in ("config", "common", "history", "main", "update_ad", "update_route", "update_geo", "geo_fetch", "install"):
    filename = name + ".sh"
    files[filename] = (base / filename).read_bytes().replace(b"\r\n", b"\n")
files["checksums.txt"] = "".join(
    f"{hashlib.sha256(b).hexdigest()}  {n}\n" for n, b in files.items()
).encode()
package = base / "manager.tar"
with tarfile.open(package, "w", format=tarfile.USTAR_FORMAT) as archive:
    for filename, content in files.items():
        entry = tarfile.TarInfo(filename)
        entry.size = len(content)
        entry.mode = 0o600
        archive.addfile(entry, io.BytesIO(content))
print(hashlib.sha256(package.read_bytes()).hexdigest())
