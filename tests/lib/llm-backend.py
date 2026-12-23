"""Disposable backend for the gateway systemd and HTTPS test."""
from http.server import BaseHTTPRequestHandler, HTTPServer
import json


class Backend(BaseHTTPRequestHandler):
    def reply(self, body):
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps(body).encode())

    def do_GET(self):
        assert self.path == "/v1/models"
        self.reply({"data": [{"id": "demo"}]})

    def do_POST(self):
        assert self.path == "/v1/responses"
        assert "Authorization" not in self.headers
        assert json.loads(self.rfile.read(int(self.headers["Content-Length"])))["model"] == "demo"
        self.reply({"output": "fixture-reply"})


HTTPServer(("127.0.0.1", 18089), Backend).serve_forever()
