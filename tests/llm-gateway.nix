{
  inputs,
  pkgs,
  system,
  ...
}:
let
  lib = inputs.nixpkgs.lib;
  evaluated =
    (lib.nixosSystem {
      inherit system;
      modules = [
        inputs.self.modules.nixos.serve-llm-gateway
        {
          serve.llm-gateway = {
            enable = true;
            keysFile = "/run/secrets/fixture-llm-gateway-keys.json";
            backends.fixture = {
              url = "http://127.0.0.1:18080";
              hostHeader = "fixture.tailnet.example";
            };
          };
        }
      ];
    }).config;
  gatewayPkg = evaluated.serve.llm-gateway.package;
in
pkgs.runCommand "llm-gateway-test"
  {
    nativeBuildInputs = [
      pkgs.curl
      pkgs.python3
    ];
  }
  ''
    set -euo pipefail
    bin=${lib.getExe gatewayPkg}
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT

    cat > "$tmp/config.json" <<'EOF'
    {
      "listen": "127.0.0.1:18088",
      "pollInterval": "1h",
      "probeTimeout": "1s",
      "upstreamTimeout": "5s",
      "backends": [
        {
          "name": "fixture",
          "url": "http://127.0.0.1:18089",
          "hostHeader": "fixture.tailnet.example",
          "priority": 100
        }
      ]
    }
    EOF

    # Fail-closed validation checks on invalid or empty key files.
    printf '{"keys":[]}\n' > "$tmp/empty-keys.json"
    if "$bin" --config "$tmp/config.json" --keys "$tmp/empty-keys.json" --validate-only 2>/dev/null; then
      echo "llm-gateway accepted empty keys file" >&2
      exit 1
    fi

    printf '{"keys":[{"name":"short","token":"too-short","models":["*"]}]}\n' > "$tmp/short-keys.json"
    if "$bin" --config "$tmp/config.json" --keys "$tmp/short-keys.json" --validate-only 2>/dev/null; then
      echo "llm-gateway accepted weak short token" >&2
      exit 1
    fi

    if "$bin" --config "$tmp/config.json" --keys "$tmp/missing-keys.json" --validate-only 2>/dev/null; then
      echo "llm-gateway accepted missing keys file" >&2
      exit 1
    fi

    token="sk-fixture-0123456789abcdef0123456789abcdef"
    cat > "$tmp/keys.json" <<EOF
    {
      "keys": [
        {
          "name": "fixture-client",
          "token": "$token",
          "models": ["qwen4-*", "qwen-image-*"],
          "backends": ["fixture"],
          "maxConcurrent": 2,
          "rpm": 30
        }
      ]
    }
    EOF

    "$bin" --config "$tmp/config.json" --keys "$tmp/keys.json" --validate-only >/dev/null

    # Start a minimal mock backend and run the compiled binary end-to-end.
    python3 - <<'PY' > "$tmp/backend.log" 2>&1 &
    from http.server import BaseHTTPRequestHandler, HTTPServer
    import json

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            if self.path == "/v1/models":
                body = json.dumps({
                    "object": "list",
                    "data": [
                        {"id": "qwen4-35b-a3b-q6kxl", "object": "model"},
                        {"id": "qwen-image-2.1-turbo", "object": "model"},
                        {"id": "hidden-model", "object": "model"},
                    ],
                }).encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
                return
            self.send_response(404)
            self.end_headers()

        def do_POST(self):
            length = int(self.headers.get("Content-Length", "0"))
            raw = self.rfile.read(length)
            reply = {
                "ok": True,
                "host": self.headers.get("Host"),
                "had_auth": "Authorization" in self.headers,
                "model": json.loads(raw).get("model"),
            }
            if self.path == "/v1/images/generations":
                assert reply["host"] == "fixture.tailnet.example" and not reply["had_auth"]
                assert reply["model"] == "qwen-image-2.1-turbo"
                assert json.loads(raw)["response_format"] == "b64_json"
                reply = {"data": [{"b64_json": "YWJj"}], "private": "not for clients"}
            body = json.dumps(reply).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *args):
            pass

    HTTPServer(("127.0.0.1", 18089), Handler).serve_forever()
    PY
    backend_pid=$!
    gw_pid=""
    cleanup() {
      rc=$?
      if (( rc != 0 )); then
        echo "=== gateway.log ===" >&2
        cat "$tmp/gateway.log" >&2 || true
        echo "=== backend.log ===" >&2
        cat "$tmp/backend.log" >&2 || true
      fi
      [[ -n "$gw_pid" ]] && kill "$gw_pid" 2>/dev/null || true
      kill "$backend_pid" 2>/dev/null || true
      [[ -n "$gw_pid" ]] && wait "$gw_pid" 2>/dev/null || true
      wait "$backend_pid" 2>/dev/null || true
      rm -rf "$tmp"
    }
    trap cleanup EXIT

    curl --fail --silent --show-error --noproxy '*' \
      --retry 20 --retry-connrefused --retry-delay 1 --max-time 2 \
      http://127.0.0.1:18089/v1/models > /dev/null

    CREDENTIALS_DIRECTORY="$tmp" "$bin" --config "$tmp/config.json" --keys "$tmp/keys.json" > "$tmp/gateway.log" 2>&1 &
    gw_pid=$!

    curl --fail --silent --show-error --noproxy '*' \
      --retry 20 --retry-connrefused --retry-delay 1 --max-time 2 \
      http://127.0.0.1:18088/healthz > /dev/null

    # Unauthenticated request must return 401.
    status=$(curl --silent --noproxy '*' -o /dev/null -w '%{http_code}' http://127.0.0.1:18088/v1/models)
    [[ "$status" == "401" ]]

    # Authenticated /v1/models filters to allowed patterns.
    models=$(curl --fail --silent --show-error --noproxy '*' \
      -H "Authorization: Bearer $token" \
      http://127.0.0.1:18088/v1/models)
    grep -Fq 'qwen4-35b-a3b-q6kxl' <<< "$models"
    if grep -Fq 'hidden-model' <<< "$models"; then
      echo "gateway leaked disallowed model in /v1/models" >&2
      exit 1
    fi

    # Inference request rewrites Host and strips Authorization.
    reply=$(curl --fail --silent --show-error --noproxy '*' \
      -H "Authorization: Bearer $token" \
      -H "Content-Type: application/json" \
      -d '{"model":"qwen4-35b-a3b-q6kxl","messages":[]}' \
      http://127.0.0.1:18088/v1/chat/completions)
    grep -Fq '"host": "fixture.tailnet.example"' <<< "$reply"
    grep -Fq '"had_auth": false' <<< "$reply"
    grep -Fq '"model": "qwen4-35b-a3b-q6kxl"' <<< "$reply"

    # Disallowed model returns 403.
    status=$(curl --silent --noproxy '*' -o /dev/null -w '%{http_code}' \
      -H "Authorization: Bearer $token" \
      -H "Content-Type: application/json" \
      -d '{"model":"hidden-model","messages":[]}' \
      http://127.0.0.1:18088/v1/chat/completions)
    [[ "$status" == "403" ]]

    # Image generation request rewrites Host and strips Authorization.
    img_reply=$(curl --fail --silent --show-error --noproxy '*' \
      -H "Authorization: Bearer $token" \
      -H "Content-Type: application/json" \
      -d '{"model":"qwen-image-2.1-turbo","prompt":"a lighthouse"}' \
      http://127.0.0.1:18088/v1/images/generations)
    python3 -c 'import json, sys; assert json.load(sys.stdin) == {"data":[{"b64_json":"YWJj"}]}' <<< "$img_reply"

    # response_format=url is rejected with 400 to avoid exposing private backend URLs.
    status=$(curl --silent --noproxy '*' -o /dev/null -w '%{http_code}' \
      -H "Authorization: Bearer $token" \
      -H "Content-Type: application/json" \
      -d '{"model":"qwen-image-2.1-turbo","prompt":"a lighthouse","response_format":"url"}' \
      http://127.0.0.1:18088/v1/images/generations)
    [[ "$status" == "400" ]]

    touch "$out"
  ''
