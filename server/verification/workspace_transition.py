"""Run from server/ with mise exec -- python3 verification/workspace_transition.py OLD."""

import base64
import http.client
import json
import os
import secrets
import signal
import subprocess as sp
import sys
import tempfile
from contextlib import closing, contextmanager
from pathlib import Path
from urllib.parse import parse_qs, urlencode, urlsplit

SERVER = Path(__file__).resolve().parents[1]
PROBE = SERVER / "verification/workspace_transition.exs"
CLIENT = "00000000-0000-0000-0000-000000000001"
CALLBACK = "tuist://oauth-callback"
VERIFIER = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
CHALLENGE = "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
LUFT = "00000000-0000-0000-0000-000000000002"
LUFT_SECRET = secrets.token_hex(32)
LUFT_CALLBACK = "https://luft.example.com/auth/callback"
PASSWORD = secrets.token_urlsafe(22) + "Ax1!"
ENV = {
    k: v
    for k, v in os.environ.items()
    if k in ("MIX_HOME", "MIX_ARCHIVES") or not k.startswith(("TUIST_", "PG", "MIX_"))
}
ENV.update(
    MIX_ENV="test",
    TUIST_GIT_UPLOAD_ENABLED="false",
    TUIST_SERVER_TEST_PORT="0",
    TUIST_HOSTED="1",
    TUIST_OAUTH_CLIENT_ID=CLIENT,
    TUIST_OAUTH_CLIENT_SECRET=secrets.token_hex(32),
    TUIST_LUFT_SERVER_OAUTH_CLIENT_ID=LUFT,
    TUIST_LUFT_SERVER_OAUTH_CLIENT_SECRET=LUFT_SECRET,
    TUIST_LUFT_SERVER_OAUTH_REDIRECT_URIS=LUFT_CALLBACK,
    TUIST_SECRET_KEY_BASE=secrets.token_hex(64),
    TUIST_SERVER_CLICKHOUSE_HTTP_PORT="8123",
)


def run(*args, cwd=SERVER):
    sp.run(args, cwd=cwd, env=ENV, check=True)


def build(root, ref):
    # Compile the entire historical application, never overlay old files on new BEAMs.
    server = root / "server"
    lib = server / "_build/test/lib"
    lib.mkdir(parents=True)
    archive = root / "server.tar"
    run("git", "archive", "-o", archive, ref, ".")
    run("tar", "-xf", archive, cwd=server)
    archive.unlink()
    for file in ["mix.exs", "mix.lock"]:
        if (server / file).read_bytes() != (SERVER / file).read_bytes():
            raise RuntimeError(f"{ref} needs a different dependency build: {file}")
    for dep in ["condukt", "noora", "mldsa", "tuist_common", "tuist_ex"]:
        (root / dep).symlink_to(SERVER.parent / dep)
    (server / "deps").symlink_to(SERVER / "deps")
    for dep in (SERVER / "_build/test/lib").iterdir():
        if dep.name != "tuist":
            (lib / dep.name).symlink_to(dep)
    run("mix", "compile", "--no-deps-check", cwd=server)
    return server


def clickhouse(sql):
    with closing(http.client.HTTPConnection("127.0.0.1", 8123, timeout=60)) as conn:
        conn.request("POST", "/", sql)
        response = conn.getresponse()
        if response.status != 200:
            raise RuntimeError(response.read().decode())


@contextmanager
def databases():
    name = "tuist_identity_" + secrets.token_hex(8)
    ENV.update(TUIST_SERVER_TEST_POSTGRES_DB=name, TUIST_SERVER_TEST_CLICKHOUSE_DB=name)
    pg = ["-h", "localhost", "-U", "postgres"]
    run("createdb", *pg, name)
    try:
        clickhouse("CREATE DATABASE " + name)
        try:
            run("mix", "run", "--no-start", "--no-compile", "priv/repo/timezone.exs")
            run("mix", "ecto.migrate", "--quiet", "--no-compile")
            yield
        finally:
            clickhouse("DROP DATABASE " + name + " SYNC")
    finally:
        run("dropdb", *pg, name)


class Replica:
    def __init__(self, process):
        self.process = process
        self.port = self.receive()

    def receive(self):
        signal.alarm(90)
        try:
            for line in self.process.stdout:
                if line.startswith("REHEARSAL "):
                    return json.loads(line[10:])
            raise RuntimeError("replica stopped before replying")
        finally:
            signal.alarm(0)

    def control(self, *args):
        print(json.dumps(args), file=self.process.stdin, flush=True)
        return self.receive()

    def request(self, path, body=None, headers=None, status=200, capable=True):
        headers = dict(headers or {})
        if capable:
            headers["x-tuist-identity"] = "user-v1"
        if body is not None:
            headers["content-type"] = "application/json"
            body = json.dumps(body)
        with closing(
            http.client.HTTPConnection("127.0.0.1", self.port, timeout=30)
        ) as conn:
            conn.request("POST" if body else "GET", path, body, headers)
            response = conn.getresponse()
            payload = response.read()
            if response.status != status:
                raise RuntimeError(
                    f"{path.split('?')[0]}: expected {status}, got {response.status}"
                )
            if status == 302:
                return parse_qs(urlsplit(response.getheader("location")).query)["code"][
                    0
                ]
            return json.loads(payload)

    def code(self, user):
        params = {
            "response_type": "code",
            "client_id": CLIENT,
            "redirect_uri": CALLBACK,
            "scope": "mcp",
            "state": "rehearsal",
            "code_challenge_method": "S256",
            "code_challenge": CHALLENGE,
        }
        return self.request(
            "/oauth2/authorize?" + urlencode(params),
            headers={"cookie": user["cookie"]},
            status=302,
        )

    def exchange(self, code):
        return self.request(
            "/oauth2/token",
            {
                "grant_type": "authorization_code",
                "client_id": CLIENT,
                "redirect_uri": CALLBACK,
                "code": code,
                "code_verifier": VERIFIER,
            },
        )

    def openid(self, code):
        basic = base64.b64encode(f"{LUFT}:{LUFT_SECRET}".encode()).decode()
        return self.request(
            "/oauth2/token",
            {
                "grant_type": "authorization_code",
                "redirect_uri": LUFT_CALLBACK,
                "code": code,
                "code_verifier": VERIFIER,
            },
            headers={"authorization": "Basic " + basic},
        )

    def bearer(self, path, pair, status=200):
        return self.request(
            path,
            headers={"authorization": "Bearer " + pair["access_token"]},
            status=status,
        )

    def refresh(self, pair, **opts):
        return self.request(
            "/oauth2/token",
            {
                "grant_type": "refresh_token",
                "client_id": CLIENT,
                "refresh_token": pair["refresh_token"],
            },
            **opts,
        )

    def login(self, handle, **opts):
        return self.request(
            "/api/auth",
            {"email": handle + "@example.com", "password": PASSWORD},
            **opts,
        )

    def organizations(self, pair):
        result = self.bearer("/api/organizations", pair)
        return {org["name"]: org["id"] for org in result["organizations"]}


@contextmanager
def replica(server):
    env = ENV.copy()
    if server == SERVER:
        # Even a complete migration configuration must leave this release linked.
        env.update(
            TUIST_PERSONAL_GRANT_READER_FLOOR_CONFIRMED="true",
            TUIST_PERSONAL_GRANT_ROTATE_LINKED="true",
            TUIST_PERSONAL_GRANT_MEMBERSHIP_SIGNUP="true",
        )
    else:
        env.pop("TUIST_PERSONAL_GRANT_PRIVATE_KEY", None)
    with sp.Popen(
        ["mix", "run", "--no-start", "--no-compile", str(PROBE)],
        cwd=server,
        env=env,
        stdin=sp.PIPE,
        stdout=sp.PIPE,
        text=True,
    ) as process:
        try:
            yield Replica(process)
        finally:
            process.stdin.close()
            try:
                process.wait(timeout=15)
            except sp.TimeoutExpired:
                process.kill()
                process.wait()


def claims(pair):
    return json.loads(
        base64.urlsafe_b64decode(pair["access_token"].split(".")[1] + "==")
    )


def overlap(old):
    with replica(old) as legacy:
        user = legacy.control("seed", "linked", PASSWORD)
        login = legacy.login("linked", capable=False)
        original = legacy.organizations(login)
        assert list(original) == ["linked"]
        device = legacy.request("/api/auth/device_codes", {})
        with replica(SERVER) as new:
            signup = new.control("seed", "fresh", PASSWORD)
            assert signup["account"] is not None
            assert claims(new.exchange(new.code(signup)))["type"] == "account"
            new.control("approve", user["id"], device["user_code"])
            poll = "/api/auth/device_code/" + device["device_code"]
            assert new.organizations(legacy.request(poll)) == original
            new.request(poll, status=400)
            pair = legacy.exchange(new.code(user))
            assert claims(pair)["type"] == "account"
            replacement = new.refresh(pair)
            assert claims(replacement)["type"] == "account"
            assert legacy.refresh(pair) == replacement
            rotated = new.request(
                "/api/auth/refresh_token",
                {"refresh_token": login["refresh_token"]},
                capable=False,
            )
            assert (
                legacy.request(
                    "/api/auth/refresh_token",
                    {"refresh_token": login["refresh_token"]},
                    capable=False,
                )
                == rotated
            )
            new.control("revoke", rotated["refresh_token"])
            legacy.request(
                "/api/auth/refresh_token",
                {"refresh_token": login["refresh_token"]},
                status=401,
            )
            job = new.control("queue")
            oidc = new.openid(legacy.control("consent", user["id"], CHALLENGE))
            assert legacy.bearer("/oauth2/userinfo", oidc)["sub"] == str(user["id"])
    with replica(old) as rollback:
        assert list(rollback.organizations(rollback.login("fresh", capable=False))) == [
            "fresh"
        ]
        rollback.control("drain", job)
        assert rollback.bearer("/oauth2/userinfo", oidc)["sub"] == str(user["id"])
        assert claims(rollback.refresh(replacement))["type"] == "account"
        assert (
            rollback.organizations(rollback.login("linked", capable=False)) == original
        )
    print(
        "PASS pre-floor: browser cookie, device redemption, OAuth and API replay, revocation, queued expiry, cold rollback"
    )


def timeout(*_):
    raise TimeoutError("replica did not reply")


def rehearse(old):
    signal.signal(signal.SIGALRM, timeout)
    ENV["TUIST_OIDC_SIGNING_KEY"] = sp.check_output(
        ["openssl", "genrsa", "2048"], text=True, env=ENV
    )
    keys = sp.check_output(
        [
            "elixir",
            "-e",
            "for k <- Tuple.to_list(:crypto.generate_key(:eddsa, :ed25519)), do: IO.puts(Base.url_encode64(k, padding: false))",
        ],
        env=ENV,
        text=True,
    ).splitlines()
    ENV["TUIST_PERSONAL_GRANT_PUBLIC_KEY"], ENV["TUIST_PERSONAL_GRANT_PRIVATE_KEY"] = (
        keys
    )
    with databases():
        overlap(old)


if __name__ == "__main__":
    if not __debug__ or len(sys.argv) != 2:
        sys.exit(__doc__)
    ref = sp.check_output(
        ["git", "rev-parse", "--verify", "--end-of-options", sys.argv[1] + "^{commit}"],
        cwd=SERVER,
        text=True,
    ).strip()
    print("Old:", ref, "Candidate: working tree", flush=True)
    run("mix", "compile")
    with tempfile.TemporaryDirectory(prefix="tuist-identity-") as directory:
        rehearse(build(Path(directory) / ref, ref))
