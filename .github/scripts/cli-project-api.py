"""Exercise the built CLI against a loopback project API without account credentials."""

import json
import os
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Projects(BaseHTTPRequestHandler):
    def respond(self, status, payload):
        data = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        if self.path != "/api/projects" or self.headers.get("Authorization") != "Bearer fixture-token":
            return self.send_error(400)
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if body != {"full_handle": "fixture/windows", "build_system": "cargo"}:
            return self.send_error(400)
        if self.server.projects:
            return self.respond(400, {"message": "Project already exists"})
        project = dict(id=42, full_name=body["full_handle"], build_system=body["build_system"],
                       default_branch="trunk", visibility="private")
        self.server.projects.append(project)
        self.respond(200, project)

    def do_GET(self):
        if self.headers.get("Authorization") != "Bearer fixture-token":
            return self.send_error(401)
        if self.path == "/api/projects":
            return self.respond(200, {"projects": self.server.projects})
        if self.path == "/api/projects/fixture/windows" and self.server.projects:
            return self.respond(200, self.server.projects[0])
        self.send_error(404)


with tempfile.TemporaryDirectory(prefix="Tuist API ") as directory, ThreadingHTTPServer(("127.0.0.1", 0), Projects) as api:
    api.projects = []
    threading.Thread(target=api.serve_forever, daemon=True).start()
    env = dict(os.environ, TUIST_URL=f"http://127.0.0.1:{api.server_port}", TUIST_TOKEN="fixture-token")

    def project(*args):
        return subprocess.run([sys.argv[1], "project", *args, "--json"], cwd=directory, env=env,
                              capture_output=True, timeout=45)

    try:
        create = ("create", "fixture/windows", "--build-system", "cargo")
        for args in (create, ("show", "fixture/windows"), ("list",)):
            result = project(*args)
            assert result.returncode == 0, result.stderr
            output = json.loads(result.stdout)
            item = output[0] if args == ("list",) else output
            assert (item["id"], item["fullName"], item["buildSystem"], item["defaultBranch"]) == (
                42, "fixture/windows", "cargo", "trunk"
            ), output
        duplicate = project(*create)
        assert duplicate.returncode != 0 and b"Project already exists" in duplicate.stderr, duplicate
    finally:
        api.shutdown()
