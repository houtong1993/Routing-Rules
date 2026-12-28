"""Publish validated daily snapshots without changing the checkout."""
import hashlib
import subprocess
import re
from datetime import datetime, timedelta, timezone, date
import sys

BRANCH = "refs/heads/srs-history"
FILES = [n + ".srs" for n in ("Ad_domains", "Ad_ips", "China_domains",
         "Global_domains", "Global_HK_domains", "Global_NoHK_domains", "OpenAI_domains")]


def git(*args, data=None):
    return subprocess.check_output(["git", *args], input=data)


def validate(ref):
    lines = []
    for name in FILES:
        blob = git("show", f"{ref}:srs/{name}")
        if not blob.startswith(b"SRS"):
            raise ValueError(name)
        lines.append(f"{hashlib.sha256(blob).hexdigest()}  {name}\n")
    if git("show", ref + ":srs/SHA256SUMS") != "".join(lines).encode():
        raise ValueError("manifest mismatch")


def update(old, today, ref, statuses):
    records = {}
    for line in old.splitlines():
        day, sha, ad, ad_day, route, route_day = line.split()
        if not re.fullmatch("[0-9a-f]{40}", sha):
            raise ValueError("invalid commit")
        if 0 <= (today - date.fromisoformat(day)).days < 30:
            records[day] = line
    last = records[max(records)].split() if records else ["-"] * 6
    row = [today.isoformat(), ref]
    for status, pos in zip(statuses, (3, 5), strict=True):
        if status not in ("ok", "same", "failed", "skip"):
            raise ValueError(status)
        row += [status, row[0] if status == "ok" else last[pos]]
    records[row[0]] = " ".join(row)
    return "".join(records[d] + "\n" for d in sorted(records, reverse=True))


def publish(statuses):
    ref = git("rev-parse", "HEAD").decode().strip()
    if git("ls-remote", "origin", "refs/heads/main").split()[0].decode() != ref:
        raise RuntimeError("main changed, retry on latest checkout")
    validate(ref)
    parents, old = [], ""
    if git("ls-remote", "origin", BRANCH):
        git("fetch", "--no-tags", "origin", BRANCH)
        parent = git("rev-parse", "FETCH_HEAD").decode().strip()
        parents = ["-p", parent]
        old = git("show", parent + ":daily.txt").decode()
    today = datetime.now(timezone(timedelta(hours=8))).date()
    content = update(old, today, ref, statuses)
    if content == old:
        return
    blob = git("hash-object", "-w", "--stdin", data=content.encode()).strip()
    tree = git("mktree", data=b"100644 blob " + blob + b"\tdaily.txt\n").decode().strip()
    commit = git("commit-tree", tree, *parents, "-m", f"SRS {today}").decode().strip()
    git("push", "origin", commit + ":" + BRANCH)


if __name__ == "__main__":
    publish(sys.argv[1:])
