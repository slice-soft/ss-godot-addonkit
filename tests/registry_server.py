"""Two https servers for tests/registry.sh. Usage: registry_server.py ROOT CERT KEY OUT

The registry wants a credential for every request and redirects .zip downloads
to the second one, the file server, which must never receive that credential.
Writes "<registry port> <file port>" to OUT/ports and every request to OUT/requests.
"""
import base64, http.server, os, socket, ssl, sys, threading

root, cert, key, out = sys.argv[1:]
ACCEPTED = {"Bearer good-token", "Basic " + base64.b64encode(b"me:pass").decode()}
lock = threading.Lock()
ports = {}


class Handler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *a):
        super().__init__(*a, directory=root)

    def log_message(self, *a):
        pass

    def do_GET(self):
        registry = self.server.server_port == ports["registry"]
        auth = self.headers.get("Authorization", "")
        with lock, open(os.path.join(out, "requests"), "a") as f:
            f.write("%s %s %s\n" % ("registry" if registry else "files", self.path, "auth" if auth else "none"))
        if registry and auth not in ACCEPTED:
            self.send_error(401)
        elif registry and self.path.endswith(".zip"):
            self.send_response(302)
            self.send_header("Location", "https://localhost:%d%s?sig=signed-secret" % (ports["files"], self.path))
            self.send_header("Content-Length", "0")
            self.end_headers()
        elif not registry and auth:
            self.send_error(400)
        else:
            super().do_GET()


class Server6(http.server.ThreadingHTTPServer):
    address_family = socket.AF_INET6


context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.load_cert_chain(cert, key)


def serve(name):
    v4 = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    ports[name] = v4.server_port
    servers = [v4]
    try:
        # Godot may try localhost as ::1 first, and does not fall back to IPv4.
        servers.append(Server6(("::1", v4.server_port), Handler))
    except OSError:
        pass  # no IPv6 here, so localhost is 127.0.0.1
    for s in servers:
        s.socket = context.wrap_socket(s.socket, server_side=True)
        threading.Thread(target=s.serve_forever).start()


serve("registry")
serve("files")
with open(os.path.join(out, "ports.tmp"), "w") as f:
    f.write("%d %d\n" % (ports["registry"], ports["files"]))
os.rename(os.path.join(out, "ports.tmp"), os.path.join(out, "ports"))
