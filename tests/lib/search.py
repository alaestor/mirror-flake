import contextlib
import importlib.util
import io
import json
import os
from pathlib import Path
import tempfile
import time
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("search", os.environ["SEARCH_SOURCE"])
search = importlib.util.module_from_spec(spec)
spec.loader.exec_module(search)


class SearchTest(unittest.TestCase):
    def test_queries_use_one_current_index_and_distinct_types(self):
        for kind in ("package", "option"):
            body = search.query_body(kind, "python linter")
            self.assertEqual(body["size"], 10)
            self.assertEqual(body["query"]["bool"]["filter"], [{"term": {"type": kind}}])
            self.assertEqual(len(body["query"]["bool"]["must"]), 2)
        self.assertIn("package_programs", json.dumps(search.query_body("package", "", "python")))
        self.assertIn("query_string", json.dumps(search.query_body("package", "", query_string="type:package")))

    def test_discovery(self):
        page = '<script defer src="/static/js/index.123.js"></script>'
        script = '''elasticsearchMappingSchemaVersion:parseInt("53"),elasticsearchUsername:"user",elasticsearchPassword:"pass",nixosChannels:JSON.parse('{"channels":[{"status":"stable","branch":"nixos-26.11"},{"status":"rolling","branch":"nixos-unstable"}]}')'''
        with patch.object(search, "request", side_effect=[page, script]):
            result = search.site_config()
        self.assertEqual(result["schema"], "53")
        self.assertEqual(result["channels"]["stable"], "nixos-26.11")
        with patch.object(search, "request", return_value="<html></html>"):
            with self.assertRaises(ValueError):
                search.site_config()

    def test_cache_expiry_refresh_and_failure(self):
        with tempfile.TemporaryDirectory() as directory, patch.dict(os.environ, {"XDG_CACHE_HOME": directory}):
            calls = []
            def fetch():
                calls.append(1)
                return len(calls)
            self.assertEqual(search.cached("a", fetch), 1)
            self.assertEqual(search.cached("a", fetch), 1)
            self.assertEqual(search.cached("a", fetch, True), 2)
            path = next((Path(directory) / "nix-site-search").iterdir())
            path.write_text(json.dumps({"time": time.time() - search.TTL - 1, "value": 99}))
            self.assertEqual(search.cached("a", fetch), 3)
            path.write_text("broken")
            with self.assertRaises(OSError):
                search.cached("a", lambda: (_ for _ in ()).throw(OSError("offline")))
            self.assertEqual(path.read_text(), "broken")

    def test_color_only_on_supported_terminals(self):
        item = {"package_attr_name": "waybar", "package_pversion": "1", "package_programs": ["waybar"]}
        for tty, term, no_color, colored in [
            (True, "xterm", None, True),
            (False, "xterm", None, False),
            (True, "dumb", None, False),
            (True, "xterm", "1", False),
        ]:
            with self.subTest(tty=tty, term=term, no_color=no_color):
                out = io.StringIO()
                out.isatty = lambda: tty
                env = {"TERM": term}
                if no_color is not None:
                    env["NO_COLOR"] = no_color
                with patch.dict(os.environ, env, clear=True), contextlib.redirect_stdout(out):
                    search.render("package", [item], True)
                self.assertEqual("\033[" in out.getvalue(), colored)
                self.assertIn("waybar", out.getvalue())
                self.assertIn("Programs:", out.getvalue())

    def test_end_to_end_output_and_cache_isolation(self):
        config = {"schema": "53", "auth": "test:test", "channels": {"stable": "nixos-26.11", "rolling": "nixos-unstable"}}
        package = {"package_attr_name": "waybar", "package_pversion": "1", "package_description": "A bar", "package_programs": ["waybar"]}
        option = {"option_name": "services.foo.enable", "option_description": "<p>Enable <em>foo</em></p>", "option_default": False}
        requests = []
        def request(url, body=None, auth=None):
            requests.append((url, body))
            source = option if body["query"]["bool"]["filter"][0]["term"]["type"] == "option" else package
            return json.dumps({"hits": {"hits": [{"_source": source}]}})
        with tempfile.TemporaryDirectory() as directory, patch.dict(os.environ, {"XDG_CACHE_HOME": directory}), \
             patch.object(search, "site_config", return_value=config), patch.object(search, "request", side_effect=request):
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                self.assertEqual(search.main(["waybar"], "np"), 0)
                self.assertEqual(search.main(["--detailed", "waybar"], "np"), 0)
                self.assertEqual(search.main(["--channel", "stable", "--detailed", "foo"], "no"), 0)
            self.assertIn("1. waybar @ 1 — A bar", out.getvalue())
            self.assertIn("Programs:", out.getvalue())
            self.assertIn("1. services.foo.enable — Enable foo", out.getvalue())
            self.assertIn("Default: false", out.getvalue())
            self.assertEqual(len(requests), 2)
            self.assertIn("latest-53-nixos-unstable", requests[0][0])
            self.assertIn("latest-53-nixos-26.11", requests[1][0])
            with patch.object(search, "request", side_effect=OSError("offline")), contextlib.redirect_stderr(io.StringIO()) as err:
                self.assertEqual(search.main(["--refresh", "waybar"], "np"), 1)
                self.assertIn("offline", err.getvalue())


if __name__ == "__main__":
    unittest.main()
