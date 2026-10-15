import json
import sys
import urllib.parse
from http.server import BaseHTTPRequestHandler, HTTPServer

port = int(sys.argv[1])
record = sys.argv[2]
mode = {"m": "ok"}


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_GET(self):
        if self.path.startswith("/mode/"):
            mode["m"] = self.path[6:]
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b"ok")

    def do_POST(self):
        if "chunked" in (self.headers.get("Transfer-Encoding") or ""):
            raw = b""
            while True:
                size = int(self.rfile.readline().strip().split(b";")[0], 16)
                if size == 0:
                    self.rfile.readline()
                    break
                raw += self.rfile.read(size)
                self.rfile.readline()
            body = raw.decode()
        else:
            n = int(self.headers.get("Content-Length", 0))
            body = self.rfile.read(n).decode()
        fields = {k: v[0] for k, v in urllib.parse.parse_qs(body, keep_blank_values=True).items()}
        fields["_ctype"] = self.headers.get("Content-Type")
        fields["_mode"] = mode["m"]
        with open(record, "a") as f:
            f.write(json.dumps(fields, ensure_ascii=False) + "\n")
        if mode["m"] == "bad":
            code, reply = 400, {"status": 0, "errors": ["user identifier is not a valid user, group, or subscribed user key"]}
        elif mode["m"] == "down":
            code, reply = 503, {"status": 0}
        else:
            good = {("atoken", "ukey"), ("azGDORePK8gMaC0QOYAMyEEuzJnyUi", "uQiRzpo4DXghDmr9QzzfQu27cmVRsG")}
            if (fields.get("token"), fields.get("user")) not in good:
                code, reply = 400, {"status": 0, "errors": ["application token is invalid"]}
            else:
                code, reply = 200, {"status": 1, "request": "r1"}
        data = json.dumps(reply).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


HTTPServer(("127.0.0.1", port), H).serve_forever()
