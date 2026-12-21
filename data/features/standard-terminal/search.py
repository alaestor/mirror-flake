#!/usr/bin/env python3
"""Search the NixOS Search backend with a small, time-limited local cache."""
import argparse
import base64
import hashlib
import html
from html.parser import HTMLParser
import json
import os
from pathlib import Path
import re
import sys
import tempfile
import time
import urllib.error
import urllib.request

SITE = "https://search.nixos.org"
TTL = 24 * 60 * 60
LIMIT = 10


class Text(HTMLParser):
    def __init__(self):
        super().__init__()
        self.parts = []

    def handle_data(self, data):
        self.parts.append(data)


def clean(value):
    if isinstance(value, list):
        return ", ".join(clean(item) for item in value)
    if isinstance(value, dict) and (value.get("spdxId") or value.get("shortName")):
        return value.get("spdxId") or value["shortName"]
    if not isinstance(value, str):
        return json.dumps(value, ensure_ascii=False, sort_keys=True)
    parser = Text()
    parser.feed(value)
    return " ".join(html.unescape(" ".join(parser.parts)).split())


def cache_dir():
    base = os.environ.get("XDG_CACHE_HOME")
    return Path(base) / "nix-site-search" if base and os.path.isabs(base) else Path.home() / ".cache/nix-site-search"


def cached(key, fetch, refresh=False):
    path = cache_dir() / (hashlib.sha256(key.encode()).hexdigest() + ".json")
    if not refresh:
        try:
            with path.open() as file:
                entry = json.load(file)
            age = time.time() - entry["time"]
            if 0 <= age < TTL:
                return entry["value"]
        except (OSError, ValueError, KeyError, TypeError):
            pass
    value = fetch()
    try:
        path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=".search-")
        try:
            with os.fdopen(fd, "w") as file:
                json.dump({"time": time.time(), "value": value}, file)
            os.replace(tmp, path)
        finally:
            if os.path.exists(tmp):
                os.unlink(tmp)
    except OSError:
        pass  # An unavailable cache must not prevent an online search.
    return value


def request(url, payload=None, auth=None):
    headers = {"User-Agent": "nix-site-search/1", "Accept": "application/json, text/html, */*"}
    body = None
    if payload is not None:
        body = json.dumps(payload).encode()
        headers["Content-Type"] = "application/json"
    if auth:
        headers["Authorization"] = "Basic " + base64.b64encode(auth.encode()).decode()
    with urllib.request.urlopen(urllib.request.Request(url, data=body, headers=headers), timeout=20) as response:
        return response.read().decode("utf-8")


def site_config():
    page = request(SITE + "/packages")
    scripts = re.findall(r'<script[^>]+src="([^"]+)"', page)
    for script in scripts:
        if not script.startswith("/static/js/index."):
            continue
        source = request(SITE + script)
        def extract(pattern):
            match = re.search(pattern, source)
            if not match:
                raise ValueError("website configuration format changed")
            return match.group(1)
        schema = extract(r'elasticsearchMappingSchemaVersion:parseInt\("(\d+)"\)')
        username = extract(r'elasticsearchUsername:"([^"]+)"')
        password = extract(r'elasticsearchPassword:"([^"]+)"')
        channels = json.loads(extract(r"nixosChannels:JSON\.parse\('([^']+)'\)"))["channels"]
        return {"schema": schema, "auth": username + ":" + password,
                "channels": {item["status"]: item["branch"] for item in channels if item["status"] in ("stable", "rolling")}}
    raise ValueError("website search configuration not found")


def query_body(kind, query, program=None, query_string=None):
    field = "package_attr_name" if kind == "package" else "option_name"
    description = "package_description" if kind == "package" else "option_description"
    must = []
    if query:
        # Match all search terms; rank name substrings above description matches.
        for word in query.split():
            must.append({"bool": {"should": [
                {"wildcard": {field: {"value": "*" + word.lower() + "*", "case_insensitive": True, "boost": 5}}},
                {"match": {description: word}},
            ], "minimum_should_match": 1}})
    if program:
        must.append({"wildcard": {"package_programs": {"value": program + "*", "case_insensitive": True}}})
    if query_string:
        must.append({"query_string": {"query": query_string}})
    rank = []
    if query:
        name = ".".join(query.lower().split()) if kind == "option" else "-".join(query.lower().split())
        rank = [{"term": {field: {"value": name, "boost": 100}}},
                {"prefix": {field: {"value": name, "case_insensitive": True, "boost": 20}}}]
    return {"size": LIMIT, "query": {"bool": {"filter": [{"term": {"type": kind}}], "must": must, "should": rank}},
            "sort": [{"_score": "desc"}, {field: "asc"}]}


def search(kind, channel, query, program, query_string, refresh):
    key = json.dumps(["v1", kind, channel, query, program, query_string], ensure_ascii=False)
    def fetch():
        config = cached("site-config-v1", site_config, refresh)
        branch = config["channels"]["rolling" if channel == "unstable" else "stable"]
        body = query_body(kind, query, program, query_string)
        url = f"{SITE}/backend/latest-{config['schema']}-{branch}/_search"
        result = json.loads(request(url, body, config["auth"]))
        hits = result["hits"]["hits"]
        return [hit["_source"] for hit in hits]
    return cached(key, fetch, refresh)


def short(value, limit=160):
    text = clean(value)
    return text if len(text) <= limit else text[:limit - 1].rstrip() + "…"


def render(kind, results, detailed):
    use_color = sys.stdout.isatty() and not os.environ.get("NO_COLOR") and os.environ.get("TERM") != "dumb"

    def color(text, code):
        return f"\033[{code}m{text}\033[0m" if use_color else str(text)

    for i, item in enumerate(results, 1):
        if kind == "package":
            name = item.get("package_attr_name", "?")
            version = item.get("package_pversion")
            desc = item.get("package_description", "")
            print(f"{i}. {color(name, '1;36')}" + (f" @ {color(version, '32')}" if version else "") + (f" — {short(desc)}" if desc else ""))
            fields = [("Programs", "package_programs"), ("Homepage", "package_homepage"),
                      ("License", "package_license"), ("Platforms", "package_platforms"),
                      ("Details", "package_longDescription")]
        else:
            name = item.get("option_name", "?")
            desc = item.get("option_description", "")
            print(f"{i}. {color(name, '1;36')}" + (f" — {short(desc)}" if desc else ""))
            fields = [("Type", "option_type"), ("Default", "option_default"),
                      ("Example", "option_example"), ("Declared by", "option_source")]
        if detailed:
            if desc and len(clean(desc)) > 160:
                print(f"   {color('Description:', '1')} {clean(desc)}")
            for label, key in fields:
                value = item.get(key)
                if value is not None and value != "" and value != []:
                    print(f"   {color(label + ':', '1')} {clean(value)}")
    if not results:
        print("No results.")


def main(argv=None, command=None):
    command = command or Path(sys.argv[0]).name
    kind = "option" if command == "no" else "package"
    parser = argparse.ArgumentParser(prog=command, description=f"Search NixOS {kind}s on search.nixos.org.")
    parser.add_argument("--channel", choices=("stable", "unstable"), default="unstable")
    parser.add_argument("--detailed", action="store_true", help="show additional metadata")
    parser.add_argument("--refresh", action="store_true", help="ignore cached results")
    if kind == "package":
        parser.add_argument("--program", help="filter by executable name prefix")
        parser.add_argument("--query-string", help="Elasticsearch query-string filter")
    parser.add_argument("query", nargs="*", help="search terms")
    args = parser.parse_args(argv)
    program = getattr(args, "program", None)
    query_string = getattr(args, "query_string", None)
    query = " ".join(args.query).strip()
    if not query and not program and not query_string:
        parser.error("provide search terms or a filter")
    try:
        render(kind, search(kind, args.channel, query, program, query_string, args.refresh), args.detailed)
    except (OSError, ValueError, KeyError, TypeError, urllib.error.URLError) as error:
        print(f"{command}: search failed: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(command=os.environ.get("NIX_SITE_SEARCH_COMMAND")))
