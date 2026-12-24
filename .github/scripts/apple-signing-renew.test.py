#!/usr/bin/env python3
"""Runs apple-signing-renew.py against a local App Store Connect and a fake `op`.

Needs OpenSSL but no credentials. Signing the test binary needs macOS, so it is
replaced here.
"""

import base64
import datetime
import http.server
import importlib.util
import json
import os
import pathlib
import plistlib
import subprocess
import tempfile
import threading
import unittest
import urllib.parse
from unittest import mock

spec = importlib.util.spec_from_file_location("renew", pathlib.Path(__file__).with_name("apple-signing-renew.py"))
renew = importlib.util.module_from_spec(spec)
spec.loader.exec_module(renew)

PASSWORD = "p12 pass'word"
BUNDLES = ["dev.tuist.app", "dev.tuist.app", "dev.tuist.code", "dev.tuist.code.live-activity"]
NAMES = ["Tuist App Ad Hoc", "Tuist App Store Connect", "Tuist Code Ad Hoc", "Tuist Code Live Activity Ad Hoc"]
UDIDS = [["A", "B", "GONE"], None, ["B"], ["B", "C"]]

FAKE_OP = """#!/usr/bin/env python3
import os, pathlib, shutil, sys
vault, args = pathlib.Path(os.environ["FAKE_VAULT"]), sys.argv[1:]
if args[0] == "read":
    reference = args[-1] if args[1] == "-n" else args[1]
    source = vault / reference.removeprefix("op://tuist-apple-signing/")
    if args[1] == "-n":
        sys.stdout.write(source.read_text())
    else:
        shutil.copy(source, args[args.index("--out-file") + 1])
else:
    assert args[:2] == ["document", "edit"] and args[3:5] == ["--vault", "tuist-apple-signing"]
    failures = vault / "failures"
    if failures.exists() and args[2] in failures.read_text().splitlines():
        # A single failure, so that putting the old file back works.
        failures.write_text("")
        sys.exit("write refused")
    target = vault / args[2] / args[args.index("--file-name") + 1]
    assert target.exists(), "a new attachment instead of a replacement"
    shutil.copy(args[5], target)
"""


def listed(der, kind="DISTRIBUTION"):
    return {"der": der, "certificateType": kind, "certificateContent": base64.b64encode(der).decode()}


def aged(der, **age):
    """Moves a certificate's notBefore, the first UTCTime in it. Nothing checks its signature."""
    start = der.index(b"\x17\x0d") + 2
    date = datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(**age)
    return der[:start] + date.strftime("%y%m%d%H%M%SZ").encode() + der[start + 13 :]


def openssl(*args, stdin=None):
    return subprocess.run(["/usr/bin/openssl", *args], input=stdin, check=True, capture_output=True).stdout


class Apple(http.server.BaseHTTPRequestHandler):
    """The endpoints the script uses. Lists have one item per page."""

    def log_message(self, *args):
        pass

    def reply(self, status, body=None):
        self.send_response(status)
        self.end_headers()
        self.wfile.write(json.dumps(body).encode() if body is not None else b"")

    def do_GET(self):
        url = urllib.parse.urlparse(self.path)
        query = dict(urllib.parse.parse_qsl(url.query))
        kind = url.path.split("/")[-1]
        items = [dict(attributes, id=id) for id, attributes in self.server.state[kind].items()]
        for key, value in query.items():
            if key.startswith("filter["):
                # Apple's filters also return partial matches.
                items = [item for item in items if value in item[key[7:-1]]]
        page = int(query.pop("page", 0))
        links = {}
        if page + 1 < len(items):
            links["next"] = f"{renew.API}{url.path}?{urllib.parse.urlencode({**query, 'page': page + 1})}"
        self.reply(200, {"data": [{"id": i["id"], "attributes": {k: v for k, v in i.items() if k != "der"}} for i in items[page : page + 1]], "links": links})

    def do_DELETE(self):
        kind, id = self.path.split("/")[-2:]
        del self.server.state[kind][id]
        self.reply(204)

    def do_POST(self):
        state = self.server.state
        data = json.loads(self.rfile.read(int(self.headers["Content-Length"])))["data"]
        attributes, id = data["attributes"], f"new-{len(state['posts'])}"
        state["posts"].append(data)
        if data["type"] == "certificates":
            certificate = self.server.authority.sign(attributes["csrContent"].encode())
            state["certificates"][id] = listed(certificate, attributes["certificateType"])
            return self.reply(201, {"data": {"id": id, "attributes": {"certificateContent": base64.b64encode(certificate).decode()}}})
        if attributes["name"] == state["refuse"] or attributes["name"] in [p["name"] for p in state["profiles"].values()]:
            return self.reply(409, {"errors": [{"code": "ENTITY_ERROR", "title": "refused"}]})
        related = {key: value["data"] for key, value in data["relationships"].items()}
        content = self.server.authority.profile(
            attributes["name"],
            state["bundleIds"][related["bundleId"]["id"]]["identifier"],
            [state["devices"][d["id"]]["udid"] for d in related.get("devices", [])],
            state["certificates"][related["certificates"][0]["id"]]["der"],
            days=365,
        )
        state["profiles"][id] = {"name": attributes["name"]}
        self.reply(201, {"data": {"id": id, "attributes": {"profileContent": base64.b64encode(content).decode()}}})


class Authority:
    """Signs certificates and profiles in Apple's place."""

    def __init__(self, directory):
        self.key, self.certificate = str(directory / "ca.key"), str(directory / "ca.pem")
        openssl("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-subj", "/CN=CA", "-keyout", self.key, "-out", self.certificate)

    def sign(self, request):
        serial = str(int.from_bytes(os.urandom(8), "big"))
        pem = openssl("x509", "-req", "-CA", self.certificate, "-CAkey", self.key, "-set_serial", serial,
                      "-days", "365", stdin=request)
        return openssl("x509", "-outform", "der", stdin=pem)

    def profile(self, name, bundle, udids, certificate, days):
        plist = {
            "Name": name,
            "Entitlements": {"application-identifier": f"U6LC622NKF.{bundle}", "get-task-allow": False},
            "DeveloperCertificates": [certificate],
            "ExpirationDate": datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None, microsecond=0) + datetime.timedelta(days=days),
        }
        if udids:
            plist["ProvisionedDevices"] = udids
        return openssl("smime", "-sign", "-nodetach", "-binary", "-outform", "der", "-signer", self.certificate, "-inkey", self.key,
                       stdin=plistlib.dumps(plist))


class Renewal(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        directory = pathlib.Path(temporary.name)
        self.authority = Authority(directory)
        self.vault = directory / "vault"
        (directory / "bin").mkdir()
        (directory / "bin/op").write_text(FAKE_OP)
        (directory / "bin/op").chmod(0o755)

        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Apple)
        self.server.authority = self.authority
        self.server.state = self.state = {
            "certificates": {"old": listed(aged(self.certificate(), days=7, minutes=1))},
            "profiles": {f"old-{i}": {"name": name} for i, name in enumerate(NAMES)} | {"other": {"name": "Tuist Code Ad Hoc 2"}},
            "bundleIds": {f"id-{bundle}": {"identifier": bundle} for bundle in BUNDLES},
            "devices": {f"id-{udid}": {"udid": udid, "status": "ENABLED"} for udid in "ABCD"},
            "posts": [],
            "refuse": None,
        }
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)

        openssl("ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", str(directory / "ec.pem"))
        environment = {
            "PATH": f"{directory / 'bin'}:{os.environ['PATH']}",
            "FAKE_VAULT": str(self.vault),
            "ASC_KEY": openssl("pkcs8", "-topk8", "-nocrypt", "-in", str(directory / "ec.pem")).decode(),
            "ASC_KEY_ID": "KEY",
            "ASC_ISSUER_ID": "issuer",
            "FORCE": "",
        }
        for patch in (
            mock.patch.dict(os.environ, environment),
            mock.patch.object(renew, "API", f"http://127.0.0.1:{self.server.server_port}"),
            mock.patch.object(renew, "test_sign", lambda work, password: None),
            mock.patch("builtins.print"),
        ):
            patch.start()
            self.addCleanup(patch.stop)

    def certificate(self):
        key = openssl("genpkey", "-algorithm", "RSA", "-pkeyopt", "rsa_keygen_bits:2048")
        with tempfile.NamedTemporaryFile() as file:
            file.write(key)
            file.flush()
            return self.authority.sign(openssl("req", "-new", "-key", file.name, "-subj", "/CN=Test"))

    def fill_vault(self, days):
        """Fills the vault; `days` are the days each profile has left."""
        self.files = {renew.CERTIFICATE: b"old p12"}
        for source, name, bundle, udids, left in zip(renew.PROFILES, NAMES, BUNDLES, UDIDS, days):
            self.files[source] = self.authority.profile(name, bundle, udids, b"old certificate", left)
        for (item, name), content in self.files.items():
            (self.vault / item).mkdir(parents=True)
            (self.vault / item / name).write_bytes(content)
        (self.vault / renew.CERTIFICATE[0] / "password").write_text(PASSWORD)

    def stored(self):
        return {(item, name): (self.vault / item / name).read_bytes() for item, name in self.files}

    def assert_untouched(self):
        self.assertEqual(self.stored(), self.files)
        self.assertEqual(list(self.state["certificates"]), ["old"])

    def test_does_nothing_until_a_profile_is_within_30_days(self):
        self.fill_vault([31, 300, 300, 300])
        renew.main()
        self.assert_untouched()
        self.assertEqual(self.state["posts"], [])

    def test_renews_everything_when_one_profile_is_due(self):
        self.fill_vault([300, 300, 300, 29])
        renew.main()
        stored = self.stored()
        self.assertEqual(sorted(self.state["certificates"]), ["new-0", "old"])

        p12 = str(self.vault / renew.CERTIFICATE[0] / renew.CERTIFICATE[1])
        key = openssl("pkcs12", "-in", p12, "-nocerts", "-nodes", "-passin", f"pass:{PASSWORD}")
        certificate = openssl("pkcs12", "-in", p12, "-nokeys", "-passin", f"pass:{PASSWORD}")
        self.assertEqual(openssl("pkey", "-pubout", stdin=key), openssl("x509", "-noout", "-pubkey", stdin=certificate))
        der = openssl("x509", "-outform", "der", stdin=certificate)

        for source, name, bundle, udids in zip(renew.PROFILES, NAMES, BUNDLES, [["A", "B"], None, ["B"], ["B", "C"]]):
            profile = renew.decode_profile(stored[source])
            self.assertEqual(profile["Name"], name)
            self.assertEqual(profile["Entitlements"]["application-identifier"], f"U6LC622NKF.{bundle}")
            self.assertEqual(profile.get("ProvisionedDevices"), udids)
            self.assertEqual(profile["DeveloperCertificates"], [der])
        types = [post["attributes"]["profileType"] for post in self.state["posts"][1:]]
        self.assertEqual(types, ["IOS_APP_ADHOC", "IOS_APP_STORE", "IOS_APP_ADHOC", "IOS_APP_ADHOC"])
        self.assertIn("other", self.state["profiles"])

    def test_force_renews_early(self):
        self.fill_vault([300] * 4)
        with mock.patch.dict(os.environ, FORCE="true"):
            renew.main()
        self.assertIn("new-0", self.state["certificates"])

    def test_force_is_refused_for_a_week_after_a_new_certificate(self):
        self.fill_vault([300] * 4)
        self.state["certificates"]["old"] = listed(aged(self.certificate(), days=6, hours=23))
        with mock.patch.dict(os.environ, FORCE="true"):
            with self.assertRaisesRegex(RuntimeError, "Refusing to force a renewal: old "):
                renew.main()
            self.assert_untouched()
            self.assertEqual(self.state["posts"], [])
            # Certificates people create to develop do not count.
            self.state["certificates"]["old"]["certificateType"] = "DEVELOPMENT"
            renew.main()
        self.assertIn("new-0", self.state["certificates"])

    def test_a_due_renewal_ignores_recent_certificates(self):
        self.fill_vault([29] * 4)
        self.state["certificates"]["old"] = listed(self.certificate())
        renew.main()
        self.assertIn("new-0", self.state["certificates"])

    def test_a_refused_profile_leaves_the_vault_alone_and_the_next_run_recovers(self):
        self.fill_vault([10] * 4)
        self.state["refuse"] = "Tuist Code Ad Hoc"
        with self.assertRaisesRegex(RuntimeError, "HTTP 409"):
            renew.main()
        self.assert_untouched()
        self.state["refuse"] = None
        renew.main()
        self.assertNotEqual(self.stored(), self.files)

    def test_a_failed_write_puts_the_items_back(self):
        self.fill_vault([10] * 4)
        (self.vault / "failures").write_text("Tuist Code Ad Hoc")
        with self.assertRaisesRegex(RuntimeError, "write refused"):
            renew.main()
        self.assert_untouched()

    def test_keeps_the_certificate_when_the_items_cannot_be_put_back(self):
        self.fill_vault([10] * 4)
        (self.vault / "failures").write_text("Tuist Code Ad Hoc")
        original = renew.write_item

        def write(item, name, content, work):
            if content == self.files[renew.CERTIFICATE]:
                raise RuntimeError("offline")
            original(item, name, content, work)

        with mock.patch.object(renew, "write_item", write), self.assertRaisesRegex(renew.RestoreFailed, "Distribution Certificate"):
            renew.main()
        self.assertIn("new-0", self.state["certificates"])


if __name__ == "__main__":
    unittest.main()
