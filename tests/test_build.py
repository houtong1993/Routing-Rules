from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
import yaml
from scripts.build import build, parse


class BuildTests(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.out = self.root / "services/A/A.yaml"
        self.group = self.root / "groups/G/G.yaml"
        self.out.parent.mkdir(parents=True)
        self.group.parent.mkdir(parents=True)
        self.group.with_name("members.yaml").write_text("description: G\nmembers: [A]")
        self.out.with_name("sources.yaml").write_text("""
description: A
sources:
  - name: one
    enabled: true
    urls: [{url: a, format: list}, {url: b, format: yaml}]
  - name: two
    enabled: true
    urls: [{url: c, format: list}]
  - name: disabled
    enabled: false
    urls: [{url: d, format: list}]
""")
        self.urls = {"a": "DOMAIN-SUFFIX,x.cn", "b": "payload: [bad]",
                     "c": "DOMAIN-SUFFIX,x.cn\nDOMAIN-SUFFIX,a.x.cn\nIP-CIDR,10.0.0.0/8,no-resolve\nIP-CIDR,10.0.0.0/8"}
        self.calls = []

    def run_build(self):
        def fetch(url):
            self.calls.append(url)
            return self.urls[url]
        return build(self.root, fetch)

    def test_exact_stable(self):
        self.assertFalse(self.run_build())
        self.assertEqual(self.calls, ["a", "c"])
        before = self.out.stat().st_mtime_ns
        for path in (self.out, self.group):
            self.assertEqual(len(yaml.safe_load(path.read_bytes())["payload"]), 4)
            self.assertIn(b"# TOTAL: 4", path.read_bytes())
        self.assertFalse(self.run_build())
        self.assertEqual(before, self.out.stat().st_mtime_ns)

    def test_fallback_and_rollback(self):
        self.urls["a"] += "\nbad"
        self.assertTrue(self.run_build())
        self.assertFalse(self.out.exists())
        self.urls["b"] = "payload:\n  - DOMAIN,y.cn"
        self.assertFalse(self.run_build())
        paths = (self.out, self.group)
        old = [p.read_bytes() for p in paths]
        self.assertIn(b"DOMAIN,y.cn", old[0])
        self.urls["c"] = "<html>Error</html>"
        self.assertTrue(self.run_build())
        self.assertEqual(old, [p.read_bytes() for p in paths])

    def test_additional_rules(self):
        rows = ["IP-ASN,20473", "USER-AGENT,TikTok*"]
        self.assertEqual(parse("\n".join(rows), "list"), rows)
        for bad in ("IP-ASN,4294967296", "IP-ASN,bad", "IP-CIDR,104.244.42.0/21"):
            with self.assertRaises(ValueError):
                parse(bad, "list")

    def test_invalid(self):
        for bad in ("", "# only", "DOMAIN,", "DOMAIN,a b", "IP-CIDR,foo/9",
                    "DOMAIN,x\nbroken", "IP-CIDR6,10.0.0.0/8", "<html>"):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                parse(bad, "list")
