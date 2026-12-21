#!/usr/bin/env bats

setup() {
    load 'test_helper'
    require_env TUIST_EXECUTABLE

    unset TUIST_CONFIG_VERBOSE TUIST_CONFIG_QUIET
    export TUIST_XDG_CACHE_HOME="${BATS_TEST_TMPDIR}/cache"
    export TUIST_XDG_STATE_HOME="${BATS_TEST_TMPDIR}/state"
    export TUIST_XDG_CONFIG_HOME="${BATS_TEST_TMPDIR}/config"

    mkdir -p "${BATS_TEST_TMPDIR}/project"
    cd "${BATS_TEST_TMPDIR}/project" || return 1
    cat > Project.swift <<'EOF'
import ProjectDescription
import ProjectDescriptionHelpers

let project = makeProject()
EOF
    cat > Tuist.swift <<'EOF'
import ProjectDescription

let tuist = Tuist()
EOF
    mkdir -p Tuist/ProjectDescriptionHelpers
    cat > Tuist/ProjectDescriptionHelpers/Project.swift <<'EOF'
import ProjectDescription

public func makeProject() -> Project {
    Project(name: "GlobalFlags", targets: [])
}
EOF
}

@test "verbose enables debug output before or after the command, overriding a false environment value" {
    export TUIST_CONFIG_VERBOSE=0

    run "$TUIST_EXECUTABLE" generate --no-open
    [ "$status" -eq 0 ]
    [[ "$output" != *"Generating project config for GlobalFlags"* ]]

    run "$TUIST_EXECUTABLE" generate --no-open --verbose
    [ "$status" -eq 0 ]
    [[ "$output" == *"Generating project config for GlobalFlags"* ]]

    run "$TUIST_EXECUTABLE" --verbose generate --no-open
    [ "$status" -eq 0 ]
    [[ "$output" == *"Generating project config for GlobalFlags"* ]]
}

@test "quiet overrides verbose logging enabled through the environment" {
    run env TUIST_CONFIG_VERBOSE=1 "$TUIST_EXECUTABLE" generate --no-open --quiet
    [ "$status" -eq 0 ]
    [[ "$output" != *"Generating project config for GlobalFlags"* ]]
    [ -d GlobalFlags.xcworkspace ]
}

@test "version does not load project configuration or report analytics on CI" {
    rm Tuist.swift
    git init -q
    git -c user.name=Fixture -c user.email=fixture@example.invalid commit --allow-empty -qm 'Test fixture'

    run env CI=true TUIST_TOKEN=not-a-real-token python3 - <<'PY'
import http.server
import os
import pathlib
import subprocess
import threading

requests = []
class Handler(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        requests.append(self.path)
        self.send_error(401)
    def log_message(self, *_):
        pass

with http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler) as server:
    endpoint = f'http://127.0.0.1:{server.server_port}'
    pathlib.Path('tuist.toml').write_text(f'project = "fixture/fixture"\nurl = "{endpoint}"\n')
    os.environ['TUIST_URL'] = endpoint
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        result = subprocess.run([os.environ['TUIST_EXECUTABLE'], 'version'], capture_output=True, text=True, timeout=30)
        assert result.returncode == 0, result.stderr
        assert result.stdout.strip(), 'Missing version output'
        assert not requests, f'version reported analytics: {requests}'
        pathlib.Path('tuist.toml').write_text('this is invalid TOML [')
        invalid = subprocess.run([os.environ['TUIST_EXECUTABLE'], 'version'], capture_output=True, text=True, timeout=30)
        assert invalid.returncode == 0, invalid.stderr
        assert invalid.stdout == result.stdout, 'Project configuration affected version output'
    finally:
        server.shutdown()
PY
    [ "$status" -eq 0 ]
}
