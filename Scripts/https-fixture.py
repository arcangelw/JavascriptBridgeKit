"""仅在验证期间监听回环地址，提供一次 HTTPS 跨来源重定向。"""

import base64
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import signal
import ssl
import subprocess
import sys
import tempfile
import threading


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path in ("/to-allowed", "/to-denied"):
            host = "localhost" if self.path == "/to-allowed" else "127.0.0.1"
            self.send_response(302)
            self.send_header("Location", f"https://{host}:{self.server.server_port}/page")
            self.end_headers()
            return
        html = b"""<!doctype html><title>HTTPS fixture</title><script>
        window.deliveries = 0;
        window.JavascriptBridge?.register('web.check', () => ++window.deliveries);
        window.probe = async name => JSON.parse(await webkit.messageHandlers[name].postMessage('{}')).error.code;
        </script>"""
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(html)))
        self.end_headers()
        self.wfile.write(html)

    def log_message(self, *args):
        pass


def run(metadata):
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        config = root / "tls.cnf"
        config.write_text("""[req]
distinguished_name=dn
[dn]
[ca]
basicConstraints=critical,CA:true
keyUsage=critical,keyCertSign,cRLSign
[server]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectAltName=DNS:localhost,IP:127.0.0.1
""")

        def openssl(*arguments):
            subprocess.run(["openssl", *arguments], cwd=root, check=True, stdout=subprocess.DEVNULL)

        openssl("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-sha256", "-days", "1", "-subj",
                "/CN=Bridge Test Root", "-config", "tls.cnf", "-extensions", "ca", "-keyout", "ca.key", "-out", "ca.pem")
        openssl("req", "-new", "-newkey", "rsa:2048", "-nodes", "-subj", "/CN=localhost",
                "-config", "tls.cnf", "-keyout", "server.key", "-out", "server.csr")
        openssl("x509", "-req", "-in", "server.csr", "-CA", "ca.pem", "-CAkey", "ca.key", "-CAcreateserial",
                "-sha256", "-days", "1", "-extfile", "tls.cnf", "-extensions", "server", "-out", "server.pem")
        openssl("x509", "-in", "ca.pem", "-outform", "DER", "-out", "ca.der")
        with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server, \
                ThreadingHTTPServer(("127.0.0.1", 0), Handler) as second:
            for listener in (server, second):
                context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
                context.load_cert_chain(root / "server.pem", root / "server.key")
                listener.socket = context.wrap_socket(listener.socket, server_side=True)
            worker = threading.Thread(target=second.serve_forever, daemon=True)
            worker.start()
            temporary = metadata.with_suffix(".writing")
            try:
                temporary.write_text(json.dumps({
                    "port": server.server_port,
                    "afterPort": second.server_port,
                    "anchor": base64.b64encode((root / "ca.der").read_bytes()).decode("ascii")
                }))
                temporary.replace(metadata)
                server.serve_forever()
            finally:
                second.shutdown()
                worker.join()


def terminate(signum, frame):
    raise SystemExit(0)


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, terminate)
    signal.pthread_sigmask(signal.SIG_UNBLOCK, {signal.SIGINT, signal.SIGTERM})
    run(Path(sys.argv[1]))
