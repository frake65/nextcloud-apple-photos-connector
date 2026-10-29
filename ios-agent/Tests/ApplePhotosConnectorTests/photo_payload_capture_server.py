#!/usr/bin/env python3
"""Loopback-only HTTPS WebDAV PUT capture endpoint for synthetic simulator tests."""
import hashlib
import http.server
import json
import os
import ssl
import sys

cert_path, key_path, output_dir, port_file = sys.argv[1:5]
os.makedirs(output_dir, exist_ok=True)


class Handler(http.server.BaseHTTPRequestHandler):
    counter = 0

    def log_message(self, *_args):
        return

    def do_MKCOL(self):
        self.send_response(201)
        self.end_headers()

    def do_PUT(self):
        Handler.counter += 1
        remaining = int(self.headers.get("Content-Length", "0"))
        digest = hashlib.sha256()
        output_path = os.path.join(output_dir, f"received-{Handler.counter}.bin")
        with open(output_path, "wb") as target:
            while remaining:
                block = self.rfile.read(min(1024 * 1024, remaining))
                if not block:
                    break
                target.write(block)
                digest.update(block)
                remaining -= len(block)
        received = os.path.getsize(output_path)
        result = {"bytes": received, "sha256": digest.hexdigest()}
        with open(output_path + ".json", "w", encoding="utf-8") as receipt:
            json.dump(result, receipt)
        body = json.dumps(result).encode("ascii")
        self.send_response(201)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.minimum_version = ssl.TLSVersion.TLSv1_2
context.load_cert_chain(certfile=cert_path, keyfile=key_path)
server.socket = context.wrap_socket(server.socket, server_side=True)
with open(port_file, "w", encoding="ascii") as port_output:
    port_output.write(str(server.server_port))
server.serve_forever()
