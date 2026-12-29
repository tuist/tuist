#!/usr/bin/env python3
"""Renews the Apple Distribution certificate and its four provisioning profiles.

Reads the items in the 1Password vault tuist-apple-signing. When a profile has
RENEW_BEFORE or less left, or FORCE is "true", it creates a new certificate and
new profiles, signs a test binary with them, and replaces the 1Password items.
A profile never outlives its certificate, so the profiles' dates cover both.
Otherwise it only checks that the App Store Connect key still works. FORCE is
refused while a certificate from the last FORCE_INTERVAL is active, so repeated
runs cannot use up the few certificates Apple allows.

The stored profiles define what to renew: name, bundle ID and devices are
copied from them. The previous certificate is never revoked, because ad-hoc
builds signed with it would stop installing. If a step fails, the 1Password
items are put back and the unused new certificate is revoked, because Apple
allows only a few active ones.

This repository's logs are public: never print device IDs or `op` output.

Environment: OP_SERVICE_ACCOUNT_TOKEN (read and write), ASC_KEY (the .p8 text of
an Admin team key), ASC_KEY_ID, ASC_ISSUER_ID, and optionally FORCE.
Runs on macOS. See infra/credential-rotation.md.
"""

import base64
import datetime
import json
import os
import pathlib
import plistlib
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

API = "https://api.appstoreconnect.apple.com"
VAULT = "tuist-apple-signing"
CERTIFICATE = ("Distribution Certificate", "distribution.p12")
PROFILES = [
    ("Tuist App Ad Hoc", "Tuist_App_Ad_Hoc.mobileprovision"),
    ("Tuist App Store Connect Provisioning Profile", "Tuist_App_Store_Connect.mobileprovision"),
    ("Tuist Code Ad Hoc", "Tuist_Code_Ad_Hoc.mobileprovision"),
    ("Tuist Code Live Activity Ad Hoc", "Tuist_Code_Live_Activity_Ad_Hoc.mobileprovision"),
]
# The build scripts select the certificate by this name.
IDENTITY = "Apple Distribution: Tuist GmbH (U6LC622NKF)"
RENEW_BEFORE = datetime.timedelta(days=30)
FORCE_INTERVAL = datetime.timedelta(days=7)
# The system binary on macOS and Linux, whatever else is on PATH.
OPENSSL = "/usr/bin/openssl"
KEYCHAIN = pathlib.Path(__file__).resolve().parents[2] / "luft/ios/distribution/keychain.sh"

TEST_SIGN = """
set -euo pipefail
source "$KEYCHAIN_SCRIPT"
keychain="$WORK/test.keychain-db"
trap 'delete_signing_keychain "$keychain"' EXIT
keychain_password=$(uuidgen)
create_signing_keychain "$keychain" "$keychain_password"
security import "$WORK/new.p12" -k "$keychain" -P "$P12_PASSWORD" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$keychain_password" "$keychain" >/dev/null
cp /usr/bin/true "$WORK/signed"
codesign --force --sign "$IDENTITY" --keychain "$keychain" "$WORK/signed"
codesign --verify --strict "$WORK/signed"
"""


class RestoreFailed(Exception):
    pass


def run(*command, stdin=None, env=None):
    result = subprocess.run(command, input=stdin, env={**os.environ, **(env or {})}, capture_output=True)
    if result.returncode:
        raise RuntimeError(f"{' '.join(command[:2])} failed: {result.stderr.decode(errors='replace').strip()}")
    return result.stdout


def token():
    """An ES256 JWT for the App Store Connect API."""

    def encode(data):
        return base64.urlsafe_b64encode(data).rstrip(b"=")

    now = int(time.time())
    header = {"alg": "ES256", "kid": os.environ["ASC_KEY_ID"], "typ": "JWT"}
    claims = {"iss": os.environ["ASC_ISSUER_ID"], "iat": now, "exp": now + 600, "aud": "appstoreconnect-v1"}
    message = b".".join(encode(json.dumps(part).encode()) for part in (header, claims))
    with tempfile.NamedTemporaryFile() as key:
        key.write(os.environ["ASC_KEY"].strip().encode() + b"\n")
        key.flush()
        der = run(OPENSSL, "dgst", "-sha256", "-sign", key.name, stdin=message)
    # OpenSSL returns a DER sequence of the integers r and s; a JWT takes both as 32 bytes.
    signature, offset = b"", 2
    for _ in range(2):
        length = der[offset + 1]
        signature += int.from_bytes(der[offset + 2 : offset + 2 + length], "big").to_bytes(32, "big")
        offset += 2 + length
    return (message + b"." + encode(signature)).decode()


def api(method, path, body=None):
    request = urllib.request.Request(
        path if path.startswith(API) else API + path,
        method=method,
        data=json.dumps(body).encode() if body else None,
        headers={"Authorization": f"Bearer {token()}", "Content-Type": "application/json"},
    )
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            return json.loads(response.read() or b"{}")
    except urllib.error.HTTPError as error:
        try:
            details = "; ".join(f"{e.get('code')}: {e.get('title')}" for e in json.loads(error.read())["errors"])
        except (ValueError, KeyError):
            details = "no details"
        raise RuntimeError(f"App Store Connect {method} {path.split('?')[0]}: HTTP {error.code} ({details})") from None


def api_list(resource, **filters):
    query = {"limit": "200", **{f"filter[{name}]": value for name, value in filters.items()}}
    page, items = api("GET", f"/v1/{resource}?{urllib.parse.urlencode(query)}"), []
    while True:
        items += page["data"]
        following = page.get("links", {}).get("next")
        if not following:
            return items
        page = api("GET", following)


def read_item(item, name, directory):
    path = directory / name
    run("op", "read", f"op://{VAULT}/{item}/{name}", "--out-file", str(path))
    return path.read_bytes()


def write_item(item, name, content, work):
    with tempfile.TemporaryDirectory(dir=work) as directory:
        source = pathlib.Path(directory, "source")
        source.write_bytes(content)
        run("op", "document", "edit", item, "--vault", VAULT, str(source), "--file-name", name)
        if read_item(item, name, pathlib.Path(directory)) != content:
            raise RuntimeError(f"1Password item {item} does not hold the file just written")


def decode_profile(content):
    return plistlib.loads(run(OPENSSL, "smime", "-inform", "der", "-verify", "-noverify", stdin=content))


def create_certificate(work):
    run(OPENSSL, "req", "-new", "-newkey", "rsa:2048", "-nodes", "-subj", f"/CN={IDENTITY}",
        "-keyout", str(work / "key.pem"), "-out", str(work / "request.pem"))
    attributes = {"certificateType": "DISTRIBUTION", "csrContent": (work / "request.pem").read_text()}
    return api("POST", "/v1/certificates", {"data": {"type": "certificates", "attributes": attributes}})["data"]


def issued(certificate):
    der = base64.b64decode(certificate["attributes"]["certificateContent"])
    start = run(OPENSSL, "x509", "-inform", "der", "-noout", "-startdate", stdin=der).decode().strip()
    return datetime.datetime.strptime(start, "notBefore=%b %d %H:%M:%S %Y GMT")


def export_p12(certificate, work, password):
    der = base64.b64decode(certificate["attributes"]["certificateContent"])
    (work / "certificate.pem").write_bytes(run(OPENSSL, "x509", "-inform", "der", stdin=der))
    subject = run(OPENSSL, "x509", "-noout", "-subject", "-nameopt", "multiline,utf8", stdin=(work / "certificate.pem").read_bytes())
    if f"= {IDENTITY}\n" not in subject.decode():
        raise RuntimeError(f"Apple issued a certificate that is not named {IDENTITY}")
    # macOS's `security import` rejects the newer algorithms OpenSSL 3 defaults to.
    run(OPENSSL, "pkcs12", "-export", "-inkey", str(work / "key.pem"), "-in", str(work / "certificate.pem"),
        "-name", IDENTITY, "-out", str(work / "new.p12"), "-passout", "env:P12_PASSWORD",
        "-keypbe", "PBE-SHA1-3DES", "-certpbe", "PBE-SHA1-3DES", "-macalg", "sha1", env={"P12_PASSWORD": password})
    return der, (work / "new.p12").read_bytes()


def create_profile(old, certificate_id, certificate_der, devices):
    """Replaces a profile at Apple with one that differs only in its certificate."""
    name = old["Name"]
    bundle = old["Entitlements"]["application-identifier"].split(".", 1)[1]
    bundle_ids = [b["id"] for b in api_list("bundleIds", identifier=bundle) if b["attributes"]["identifier"] == bundle]
    if len(bundle_ids) != 1:
        raise RuntimeError(f"Expected one bundle ID {bundle}, found {len(bundle_ids)}")
    udids = old.get("ProvisionedDevices")
    relationships = {
        "bundleId": {"data": {"type": "bundleIds", "id": bundle_ids[0]}},
        "certificates": {"data": [{"type": "certificates", "id": certificate_id}]},
    }
    if udids:
        # Apple rejects devices that were disabled or removed since the last renewal.
        enabled = [devices[udid] for udid in udids if udid in devices]
        if not enabled:
            raise RuntimeError(f"No device of {name} is enabled in the developer account")
        if len(enabled) < len(udids):
            print(f"::warning::{name}: dropped {len(udids) - len(enabled)} devices that are no longer enabled")
        relationships["devices"] = {"data": [{"type": "devices", "id": device} for device in enabled]}
    # Builds select profiles by name, so the new one needs the same name and the
    # old one has to go first. Installed builds and the 1Password copy keep theirs.
    for profile in api_list("profiles", name=name):
        if profile["attributes"]["name"] == name:
            api("DELETE", f"/v1/profiles/{profile['id']}")
    attributes = {"name": name, "profileType": "IOS_APP_ADHOC" if udids else "IOS_APP_STORE"}
    created = api("POST", "/v1/profiles", {"data": {"type": "profiles", "attributes": attributes, "relationships": relationships}})
    content = base64.b64decode(created["data"]["attributes"]["profileContent"])

    new = decode_profile(content)
    if new["Name"] != name or certificate_der not in new["DeveloperCertificates"]:
        raise RuntimeError(f"{name}: the new profile has another name or certificate")
    changed = sorted(key for key, value in old["Entitlements"].items() if new["Entitlements"].get(key) != value)
    if changed:
        raise RuntimeError(f"{name}: the new profile changes the entitlements {', '.join(changed)}")
    return content


def test_sign(work, password):
    run("bash", "-c", TEST_SIGN, env={"WORK": str(work), "KEYCHAIN_SCRIPT": str(KEYCHAIN), "P12_PASSWORD": password, "IDENTITY": IDENTITY})


def store(new, old, work):
    """Replaces every item, or puts back the ones it touched."""
    touched = []
    try:
        for (item, name), content in new.items():
            touched.append((item, name))
            write_item(item, name, content, work)
    except BaseException as error:
        failed = []
        for item, name in touched:
            try:
                write_item(item, name, old[item, name], work)
            except Exception:
                failed.append(item)
        if failed:
            raise RestoreFailed(
                f"{error}. Could not restore {', '.join(failed)}, so the items in {VAULT} may not match and signed "
                "builds may fail. Restore them from 1Password's item history, or revoke the new certificate and run this "
                "workflow again with force"
            ) from error
        raise


def renew(old_files, old_profiles, work):
    old_files = {CERTIFICATE: read_item(*CERTIFICATE, work), **old_files}
    password = run("op", "read", "-n", f"op://{VAULT}/{CERTIFICATE[0]}/password").decode()
    devices = {d["attributes"]["udid"]: d["id"] for d in api_list("devices", status="ENABLED")}
    certificate = create_certificate(work)
    print(f"Created certificate {certificate['id']}")
    try:
        der, p12 = export_p12(certificate, work, password)
        new_files = {CERTIFICATE: p12}
        for source, profile in old_profiles.items():
            new_files[source] = create_profile(profile, certificate["id"], der, devices)
            print(f"Created profile {profile['Name']}")
        test_sign(work, password)
        store(new_files, old_files, work)
    except RestoreFailed:
        raise  # 1Password may hold the new certificate.
    except BaseException:
        api("DELETE", f"/v1/certificates/{certificate['id']}")
        print(f"Revoked the unused certificate {certificate['id']}; 1Password holds the previous files")
        raise
    return min(decode_profile(content)["ExpirationDate"] for source, content in new_files.items() if source != CERTIFICATE)


def main():
    with tempfile.TemporaryDirectory() as directory:
        work = pathlib.Path(directory)
        files = {source: read_item(*source, work) for source in PROFILES}
        profiles = {source: decode_profile(content) for source, content in files.items()}
        expires = min(profile["ExpirationDate"] for profile in profiles.values())
        # Every run uses the key, so a revoked one fails long before a renewal needs it.
        certificates = api_list("certificates")
        print(f"The signing files expire on {expires:%Y-%m-%d}")
        now = datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
        if expires - now > RENEW_BEFORE:
            if os.environ.get("FORCE") != "true":
                print("Nothing to renew")
                return
            recent = [c["id"] for c in certificates
                      if c["attributes"]["certificateType"] == "DISTRIBUTION" and now - issued(c) < FORCE_INTERVAL]
            if recent:
                raise RuntimeError(
                    f"Refusing to force a renewal: {', '.join(recent)} was created less than {FORCE_INTERVAL.days} days "
                    "ago. Wait, or revoke it if nothing uses it"
                )
        print(f"Renewed the signing files; they expire on {renew(files, profiles, work):%Y-%m-%d}")


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, RestoreFailed) as error:
        sys.exit("::error::" + " ".join(str(error).split()))
