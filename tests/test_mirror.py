from unittest import TestCase
from unittest.mock import patch, call
from urllib.error import HTTPError
from scripts.build import download


class MirrorTests(TestCase):
    url = "https://raw.githubusercontent.com/org/repo/main/a/b.yaml"

    @patch("scripts.build.read_response")
    def test_transient_failure(self, read):
        read.side_effect = [HTTPError(self.url, 503, "busy", {}, None), "ok"]
        self.assertEqual(download(self.url), "ok")
        self.assertEqual(read.call_args_list, [
            call(self.url), call("https://cdn.jsdelivr.net/gh/org/repo@main/a/b.yaml")])

    @patch("scripts.build.read_response")
    def test_missing_file(self, read):
        read.side_effect = HTTPError(self.url, 404, "missing", {}, None)
        with self.assertRaises(HTTPError):
            download(self.url)
        read.assert_called_once_with(self.url)
