# A DNS-over-HTTPS JSON stand-in for the e2e test: every name resolves
# except those starting with "notyet", which stay NXDOMAIN.
import http.server, json, sys, urllib.parse
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        q = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
        name = q.get("name", [""])[0]
        ok = not name.startswith("notyet")
        body = {"Status": 0, "Answer": [{"name": name, "type": 1, "data": "104.16.230.132"}]} if ok else {"Status": 3}
        data = json.dumps(body).encode()
        self.send_response(200); self.send_header("content-type", "application/dns-json")
        self.send_header("content-length", str(len(data))); self.end_headers(); self.wfile.write(data)
    def log_message(self, *a): pass
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
