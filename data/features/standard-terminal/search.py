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


def package_query(query, program, query_string):
    # Ranking parameters from the NixOS Search frontend's Search/Query.elm
    # (0633802b287edf0ef597edbdf062c3dc62ef5fb4, MIT). Keep these together:
    # the upstream ranking was tuned against a benchmark, not by hand.
    # Copyright (c) 2020-2026 Rok Garbas and the nixos-search contributors
    #
    # Permission is hereby granted, free of charge, to any person obtaining
    # a copy of this software and associated documentation files (the
    # "Software"), to deal in the Software without restriction, including
    # without limitation the rights to use, copy, modify, merge, publish,
    # distribute, sublicense, and/or sell copies of the Software, and to
    # permit persons to whom the Software is furnished to do so, subject to
    # the following conditions:
    #
    # The above copyright notice and this permission notice shall be
    # included in all copies or substantial portions of the Software.
    #
    # THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
    # EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
    # MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
    # NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE
    # LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION
    # OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION
    # WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
    def keyword(kind, field, value, **params):
        return {kind: {field: {"value": value, **params}}}

    def multi(kind, value, fields, **params):
        return {"multi_match": {"type": kind, "query": value, "fields": fields, **params}}

    def variants(words):
        return dict.fromkeys(variant for word in words
                             for variant in (word.replace("_", "-"), word.replace("-", "_"), word))

    field = "package_attr_name"
    words = query.lower().split()
    positive = [word for word in words if not word.startswith("-")]
    negative = [word[1:] for word in words if word.startswith("-")]
    filters = [{"term": {"type": "package"}}]
    if program:
        filters.append(keyword("wildcard", "package_programs", program + "*", case_insensitive=True))
    if query_string:
        filters.append({"query_string": {"query": query_string}})
    clauses = {"filter": filters, "must_not": [
        keyword("wildcard", field, f"*{word}*", case_insensitive=True) for word in variants(negative)
    ]}
    body = {"size": LIMIT, "query": {"bool": clauses}, "sort": [{"_score": "desc"}, {field: "asc"}]}
    if not positive:
        return body

    matches = []
    if len(positive) > 1:
        matches.append({"constant_score": {"boost": 110.0, "filter": multi(
            "phrase", " ".join(positive), ["package_description^7.42", "package_longDescription^1"]
        )}})
    matches.append(multi("best_fields", positive[-1], [
        "package_attr_name^0.378", "package_programs^0.441", "package_mainProgram^0.413", "package_pname^0.30000000000000004"
    ], fuzziness="1", prefix_length=1, minimum_should_match="20%", _name="fuzzy_" + "_".join(positive)))
    matches.extend(keyword("wildcard", field, f"*{word}*", case_insensitive=True) for word in variants(positive))
    clauses["must"] = [{"dis_max": {"tie_breaker": 0.387, "queries": matches}}]

    rank = [keyword("term", field, "-".join(positive), boost=127.0),
            keyword("prefix", field, "".join(positive), boost=16.4, case_insensitive=True)]
    if len(positive) > 1:
        rank.append(multi("cross_fields", " ".join(positive[:-1]), [
            "package_pname.edge^3.52", "package_description^1.17", "package_programs^117"
        ], analyzer="keyword"))
    rank.extend([
        keyword("prefix", "package_pname", "".join(positive), boost=10.1, case_insensitive=True),
        {"rank_feature": {"field": "package_repology_repos", "boost": 328.0, "log": {"scaling_factor": 5140.0}}},
        {"rank_feature": {"field": "package_repology_repos", "boost": 5.0,
                          "_name": "popularity_package_repology_repos", "saturation": {"pivot": 13.5}}},
        {"bool": {"boost": 0.364, "must": [{"rank_feature": {
            "field": "package_dep_count", "sigmoid": {"pivot": 7580.0, "exponent": 0.434}
        }}], "should": [multi("best_fields", word, [
            "package_longDescription.edge^12", "package_attr_set^2.97", "package_attr_name.edge^0.307"
        ], analyzer="lowercase", boost=0.128) for word in dict.fromkeys(positive)]}},
        keyword("wildcard", "package_programs", ".".join(positive), boost=12.8, case_insensitive=True),
    ])
    clauses["should"] = rank
    # Re-rank the top 100 candidates to favour shorter attribute names.
    body["sort"] = [{"_score": "desc"}]
    body["rescore"] = {"window_size": 100, "query": {
        "rescore_query_weight": 30.3,
        "rescore_query": {"function_score": {"script_score": {"script": {
            "source": "doc['package_attr_name'].size() == 0 ? 0 : 1.0 / doc['package_attr_name'].value.length()"
        }}}},
    }}
    return body


def query_body(kind, query, program=None, query_string=None):
    if kind == "package":
        return package_query(query, program, query_string)
    field = "option_name"
    description = "option_description"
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
        name = ".".join(query.lower().split())
        rank = [{"term": {field: {"value": name, "boost": 100}}},
                {"prefix": {field: {"value": name, "case_insensitive": True, "boost": 20}}}]
    return {"size": LIMIT, "query": {"bool": {"filter": [{"term": {"type": kind}}], "must": must, "should": rank}},
            "sort": [{"_score": "desc"}, {field: "asc"}]}


def search(kind, channel, query, program, query_string, refresh):
    key = json.dumps(["v2" if kind == "package" else "v1", kind, channel, query, program, query_string], ensure_ascii=False)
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
