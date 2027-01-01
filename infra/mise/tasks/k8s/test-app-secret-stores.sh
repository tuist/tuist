#!/usr/bin/env bash
#MISE description="Reconcile app ClusterSecretStores with real ESO on a disposable API server (no credentials)"

# Requires ESO v2.3.0 built with the fake provider (upstream revision
# 6a1373e338a03345e11e55951c41bd3049fde555), its unmodified deploy/crds/bundle.yaml,
# and Kubernetes 1.36 envtest binaries. Nothing is downloaded by this test.
#
# ESO_BINARY=/path/to/external-secrets ESO_CRDS=/path/to/deploy/crds/bundle.yaml \
#   KUBEBUILDER_ASSETS=/path/to/envtest infra/mise/tasks/k8s/test-app-secret-stores.sh
#
# Only the 1Password provider is substituted. Store conditions, token-sync
# ExternalSecrets, chart templates, CRD validation and ESO reconciliation are real.
# The independent mapping below checks all seven rendered store instances (four
# production apps, plus observability in each environment). Negative cases must
# have a controller namespace-denial event, not merely fail to become Ready.
# A widened-condition control must produce a Secret and trip the same assertion.
# Admission uses the actual deployer policy with impersonated workflow groups;
# RBAC, 1Password authentication, webhooks, workloads and garbage collection are
# outside this check. In particular, namespace conditions do NOT filter item names.

set -euo pipefail

: "${ESO_BINARY:?set ESO_BINARY to the ESO v2.3.0 controller with the fake provider}"
: "${ESO_CRDS:?set ESO_CRDS to ESO v2.3.0 deploy/crds/bundle.yaml}"
: "${KUBEBUILDER_ASSETS:?set KUBEBUILDER_ASSETS to Kubernetes 1.36 envtest binaries}"
for tool in python3 openssl helm yq; do command -v "$tool" >/dev/null; done
for binary in "$ESO_BINARY" "$KUBEBUILDER_ASSETS/etcd" "$KUBEBUILDER_ASSETS/kube-apiserver" "$KUBEBUILDER_ASSETS/kubectl"; do
  [[ -x "$binary" ]] || { echo "FAIL: executable not found: $binary" >&2; exit 1; }
done
[[ -r "$ESO_CRDS" ]] || { echo "FAIL: CRD bundle not found: $ESO_CRDS" >&2; exit 1; }

ROOT="$(git rev-parse --show-toplevel)"
work="$(mktemp -d)"
pids=()
cleanup() {
  local result=$? p i
  if (( result != 0 )); then
    for log in "$work"/*.log; do echo "--- $log" >&2; tail -30 "$log" >&2; done
  fi
  for ((i=${#pids[@]}-1; i>=0; i--)); do kill "${pids[i]}" 2>/dev/null || true; done
  for _ in {1..25}; do
    local alive=false
    for p in "${pids[@]}"; do if kill -0 "$p" 2>/dev/null; then alive=true; fi; done
    if [[ "$alive" == false ]]; then break; fi
    sleep 0.2
  done
  for p in "${pids[@]}"; do kill -9 "$p" 2>/dev/null || true; done
  wait 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
umask 077

# Hold all three sockets until they have distinct ports. All clients use our
# explicit kubeconfig, never the caller's context or in-cluster credentials.
read -r etcd_port peer_port api_port < <(python3 - <<'PY'
import socket
sockets = [socket.socket() for _ in range(3)]
for sock in sockets:
    sock.bind(("127.0.0.1", 0))
print(*(sock.getsockname()[1] for sock in sockets))
PY
)
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=app-store-test-ca \
  -keyout "$work/ca.key" -out "$work/ca.crt" 2>/dev/null
openssl genrsa -out "$work/sa.key" 2048 2>/dev/null
openssl rsa -in "$work/sa.key" -pubout -out "$work/sa.pub" 2>/dev/null
openssl req -newkey rsa:2048 -nodes -subj /CN=admin/O=system:masters \
  -keyout "$work/admin.key" -out "$work/admin.csr" 2>/dev/null
openssl x509 -req -in "$work/admin.csr" -CA "$work/ca.crt" -CAkey "$work/ca.key" \
  -CAcreateserial -days 1 -out "$work/admin.crt" 2>/dev/null
cat >"$work/config" <<EOF
apiVersion: v1
kind: Config
clusters:
  - name: disposable
    cluster: {server: "https://127.0.0.1:$api_port", insecure-skip-tls-verify: true}
users:
  - name: admin
    user: {client-certificate: "$work/admin.crt", client-key: "$work/admin.key"}
contexts:
  - name: disposable
    context: {cluster: disposable, user: admin}
current-context: disposable
EOF
export KUBECONFIG="$work/config"
kc() { "$KUBEBUILDER_ASSETS/kubectl" --kubeconfig "$work/config" --request-timeout=10s "$@"; }

"$KUBEBUILDER_ASSETS/etcd" --data-dir "$work/etcd" --listen-client-urls "http://127.0.0.1:$etcd_port" \
  --advertise-client-urls "http://127.0.0.1:$etcd_port" --listen-peer-urls "http://127.0.0.1:$peer_port" \
  --initial-advertise-peer-urls "http://127.0.0.1:$peer_port" --initial-cluster "default=http://127.0.0.1:$peer_port" \
  >"$work/etcd.log" 2>&1 &
pids+=($!)
"$KUBEBUILDER_ASSETS/kube-apiserver" --etcd-servers "http://127.0.0.1:$etcd_port" \
  --bind-address 127.0.0.1 --secure-port "$api_port" --cert-dir "$work/serving" \
  --client-ca-file "$work/ca.crt" --authorization-mode RBAC \
  --service-account-issuer https://kubernetes.default.svc --service-account-key-file "$work/sa.pub" \
  --service-account-signing-key-file "$work/sa.key" --service-cluster-ip-range 10.0.0.0/24 \
  --disable-admission-plugins ServiceAccount >"$work/apiserver.log" 2>&1 &
pids+=($!)
for _ in {1..120}; do kc get --raw /readyz >/dev/null 2>&1 && break; sleep 0.5; done
kc get --raw /readyz >/dev/null
kc apply --server-side -f "$ESO_CRDS" >/dev/null
kc wait --for=condition=Established --timeout=60s -f "$ESO_CRDS" >/dev/null
env -u KUBERNETES_SERVICE_HOST -u KUBERNETES_SERVICE_PORT KUBECONFIG="$work/config" \
  "$ESO_BINARY" --metrics-addr=0 --live-addr=0 --enable-leader-election=false \
  >"$work/controller.log" 2>&1 &
pids+=($!)

export ROOT KUBEBUILDER_ASSETS
python3 -I -u - <<'PY'
import base64
import copy
import json
import os
from pathlib import Path
import subprocess
import time

ROOT = Path(os.environ["ROOT"])
KUBECTL = [str(Path(os.environ["KUBEBUILDER_ASSETS"]) / "kubectl"),
           "--kubeconfig", os.environ["KUBECONFIG"], "--request-timeout=10s"]
# This inventory is deliberately NOT inferred from the conditions under test.
# These four apps are production-only; observability exists in all three envs.
PRODUCTION_APPS = {
    "onepassword-slack": ("slack", "SLACK_INVITATION_APP", "slack-deployment"),
    "onepassword-typesense": ("typesense", "TYPESENSE_API_KEY", "typesense-deployment"),
    "onepassword-mdm": ("mdm", "MDM", "mdm-deployment"),
    "onepassword-tuist-ops": ("tuist-ops", "TUIST_OPS_BOT", "tuist-ops-deployment"),
}
OBSERVABILITY = {"onepassword-observability": ("observability", "PULSE_TOKEN", "pulse-deployment")}
checks = 0


def run(args, data=None, check=True):
    result = subprocess.run([str(arg) for arg in args], input=data, text=True,
                            capture_output=True, timeout=90, cwd=ROOT)
    if check and result.returncode:
        raise RuntimeError(f"{' '.join(str(arg) for arg in args)}:\n{result.stderr}\n{result.stdout}")
    return result


def kc(*args, data=None, check=True):
    return run(KUBECTL + list(args), data, check)


def apply(objects):
    if not isinstance(objects, list):
        objects = [objects]
    kc("apply", "-f", "-", data=json.dumps({"apiVersion": "v1", "kind": "List", "items": objects}))


def yaml_documents(text):
    result = run(["yq", "eval-all", "-o=json", "-I=0", ". as $doc ireduce ([]; . + [$doc])", "-"], text)
    documents = json.loads(result.stdout)
    return [item for doc in documents if doc for item in (doc["items"] if doc.get("kind") == "List" else [doc])]


def manifest(path, environment):
    return yaml_documents((ROOT / path).read_text().replace("__ENV__", environment))


def resources(kind):
    args = ["get", kind, "-o", "json"]
    if kind != "clustersecretstores":
        args += ["-A"]
    return json.loads(kc(*args).stdout)["items"]


def coordinates(obj):
    return obj["metadata"].get("namespace", ""), obj["metadata"]["name"]


def ready(obj):
    return next((c for c in obj.get("status", {}).get("conditions", []) if c["type"] == "Ready"), {})


def decoded(secret):
    return {key: base64.b64decode(value).decode() for key, value in secret.get("data", {}).items()}


def wait_for(description, predicate):
    deadline = time.monotonic() + 60
    while time.monotonic() < deadline:
        if predicate():
            return
        time.sleep(0.25)
    raise AssertionError(f"timed out: {description}")


def passed(description):
    global checks
    checks += 1
    print(f"ok   {description}")


def external_secret(namespace, name, store, key="APP_FIXTURE", prop="password"):
    remote = {"key": key}
    if prop:
        remote["property"] = prop
    return {"apiVersion": "external-secrets.io/v1", "kind": "ExternalSecret",
            "metadata": {"namespace": namespace, "name": name},
            "spec": {"secretStoreRef": {"kind": "ClusterSecretStore", "name": store},
                     "target": {"name": name}, "refreshPolicy": "OnChange",
                     "data": [{"secretKey": "value", "remoteRef": remote}]}}


def assert_denied(probe, secrets, events, obj):
    location = coordinates(probe)
    assert location not in secrets, f"unauthorized Secret materialized: {location}"
    condition = ready(obj)
    uid = obj.get("metadata", {}).get("uid")
    if not uid:
        return False
    return (condition.get("status") == "False" and condition.get("reason") == "SecretSyncedError"
            and any(event.get("involvedObject", {}).get("uid") == uid
                    and "denied by spec.condition" in event.get("message", "") for event in events))


def check_probes(probes, mapping, values):
    pending = set()

    def reconciled():
        pending.clear()
        secrets = {coordinates(s): s for s in resources("secrets")}
        actual = {coordinates(es): es for es in resources("externalsecrets")}
        events = resources("events")
        for probe in probes:
            location = coordinates(probe)
            namespace, _ = location
            store = probe["spec"]["secretStoreRef"]["name"]
            # onepassword is trusted, all other access must match this mapping.
            allowed = namespace in (mapping[store][0], "onepassword")
            obj = actual.get(location, {})
            if allowed:
                if location not in secrets or ready(obj).get("status") != "True":
                    pending.add(location)
                else:
                    assert decoded(secrets[location]) == {"value": values[store]}, location
            elif not assert_denied(probe, secrets, events, obj):
                pending.add(location)
        return not pending

    try:
        wait_for("namespace access matrix", reconciled)
    except AssertionError as error:
        raise AssertionError(f"{error}; pending: {sorted(pending)}") from error
    passed(f"{environment}: {len(probes)} app/trusted successes and cross-namespace data/token denials")


def secret_equals(namespace, name, expected):
    result = kc("-n", namespace, "get", "secret", name, "--ignore-not-found", "-o", "json")
    return bool(result.stdout) and decoded(json.loads(result.stdout)) == expected


def chart_secrets(chart, namespace, args, template):
    rendered = run(["helm", "template", "integration", ROOT / "infra/helm" / chart,
                    "--namespace", namespace, *args, "--show-only", template]).stdout
    documents = yaml_documents(rendered)
    assert documents and all(doc["kind"] == "ExternalSecret" for doc in documents)
    for doc in documents:
        doc["metadata"].setdefault("namespace", namespace)
    apply(documents)
    return documents


for environment in ("staging", "canary", "production"):
    print(f"--- {environment}")
    # Every environment starts without previous ES status, Secrets or stores.
    kc("delete", "externalsecrets", "--all", "-A", "--wait=false")
    kc("delete", "secrets", "--all", "-A", "--wait=false")
    kc("delete", "clustersecretstores", "--all", "--wait=false")
    mapping = {**OBSERVABILITY, **(PRODUCTION_APPS if environment == "production" else {})}
    namespaces = {"onepassword", "observability", "slack", "typesense", "mdm", "tuist-ops",
                  "luft", "vm-image-registry", f"symptoms-{environment}", f"tuist-{environment}",
                  "untrusted-app"}
    apply([{"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": ns}} for ns in sorted(namespaces)])
    documents = manifest("infra/k8s/mgmt/app-secret-stores.yaml", environment)
    if environment == "production":
        documents += manifest("infra/k8s/mgmt/app-secret-stores-production.yaml", environment)
    assert all(doc["kind"] in ("ClusterSecretStore", "ExternalSecret") for doc in documents)
    stores = {doc["metadata"]["name"]: doc for doc in documents if doc["kind"] == "ClusterSecretStore"}
    syncs = [doc for doc in documents if doc["kind"] == "ExternalSecret"]
    assert len(stores) == len(mapping) and set(stores) == set(mapping), "store inventory drift"
    assert len(syncs) == len(mapping), "missing or duplicate token self-sync"
    values, tokens, references = {}, {}, {}
    for name, store in stores.items():
        namespace = mapping[name][0]
        provider = store["spec"]["provider"]["onepasswordSDK"]
        assert provider["vault"] == f"tuist-k8s-{environment}-{namespace}"
        ref = provider["auth"]["serviceAccountSecretRef"]
        assert ref == {"name": f"{namespace}-onepassword-sa-token", "namespace": "onepassword", "key": "token"}
        references[name] = ref
        values[name] = f"synthetic-{environment}-{namespace}"
        tokens[name] = f"ops_synthetic_{environment}_{namespace}"
        fake_data = {"APP_FIXTURE": json.dumps({"password": values[name]}),
                     "ESO_SERVICE_ACCOUNT_TOKEN/credential": f"  {tokens[name]}\n",
                     "PULSE_TOKEN/password": "  synthetic-dashboard\n",
                     "PULSE_SENTRY_WRITER/password": " synthetic-sentry ",
                     "PULSE_SYMPTOMS_READER/password": " synthetic-symptoms\n",
                     "MDM": json.dumps({key: f"  synthetic-{key}\n" for key in
                                       ("nanomdm-api-key", "nanodep-api-key", "scep-challenge",
                                        "webhook-hmac-key", "scep-ca-cert-pem", "scep-ca-key-pem")})}
        # Do not change conditions or any other part of the rendered store.
        store["spec"]["provider"] = {"fake": {"data": [{"key": k, "value": v} for k, v in fake_data.items()]}}
        apply({"apiVersion": "v1", "kind": "Secret", "metadata": {"namespace": "onepassword", "name": ref["name"]},
               "stringData": {"token": "ops_synthetic_bootstrap", "preserved": "synthetic-unrelated-key"}})
    assert len({ref["name"] for ref in references.values()}) == len(mapping), "shared token Secret"
    for sync in syncs:
        spec = sync["spec"]
        name = spec["secretStoreRef"]["name"]
        assert spec["secretStoreRef"]["kind"] == "ClusterSecretStore" and name in mapping
        assert coordinates(sync) == ("onepassword", references[name]["name"])
        assert spec["refreshPolicy"] == "OnChange"
        assert spec["target"]["creationPolicy"] == "Merge" and spec["target"]["deletionPolicy"] == "Retain"
        assert spec["target"]["name"] == references[name]["name"]
    assert {sync["spec"]["secretStoreRef"]["name"] for sync in syncs} == set(mapping)
    apply(list(stores.values()))
    wait_for("all stores Ready", lambda: len(resources("clustersecretstores")) == len(mapping)
             and all(ready(store).get("status") == "True" for store in resources("clustersecretstores")))
    apply(syncs)
    for name in mapping:
        expected = {"token": tokens[name], "preserved": "synthetic-unrelated-key"}
        wait_for(f"{name} token self-sync", lambda: secret_equals("onepassword", references[name]["name"], expected))
        passed(f"{environment}: {name} token self-sync trims the token and preserves unrelated Merge data")

    probes = []
    for name, (app, _, _) in mapping.items():
        for namespace in sorted(namespaces):
            probes.append(external_secret(namespace, f"probe-{name}", name))
            if namespace not in (app, "onepassword"):
                probes.append(external_secret(namespace, f"token-{name}", name,
                                              "ESO_SERVICE_ACCOUNT_TOKEN/credential", ""))
    apply(probes)
    check_probes(probes, mapping, values)

    pulse = chart_secrets("pulse", "observability",
                          (["-f", ROOT / "infra/helm/pulse/values-production.yaml"] if environment == "production" else [])
                          + ["--set", f"environment={environment},storage.bucket=tuist-pulso-{environment}",
                             "--set", "dashboard.enabled=true"],
                          "templates/dashboard-auth.yaml")
    assert len(pulse) == 1
    assert pulse[0]["spec"]["secretStoreRef"] == {"name": "onepassword-observability", "kind": "ClusterSecretStore"}
    pulse_expected = {"passwd": "dashboard:ro=synthetic-dashboard\ntuist:wo=synthetic-dashboard\n"
                      "sentry:wo=synthetic-sentry\nsymptoms:ro=synthetic-symptoms\n",
                      "ingest-username": "tuist", "ingest-password": "synthetic-dashboard"}
    wait_for("rendered Pulse Secret bytes", lambda: secret_equals("observability", "pulse-dashboard-auth", pulse_expected))
    passed(f"{environment}: rendered Pulse passwd, ingestion user/password and writer/reader credentials match exactly")
    if environment == "production":
        mdm = chart_secrets("mdm", "mdm", ["-f", ROOT / "infra/helm/mdm/values-production.yaml",
                            "--set", "image.tag=synthetic", "--set", "images.scep.tag=synthetic",
                            "--set", "images.nanomdm.tag=synthetic", "--set", "images.nanodep.tag=synthetic",
                            "--set", "images.enroller.tag=synthetic"], "templates/secrets.yaml")
        assert len(mdm) == 3
        for doc in mdm:
            assert doc["spec"]["secretStoreRef"] == {"name": "onepassword-mdm", "kind": "ClusterSecretStore"}
            target = doc["spec"]["target"]["name"]
            if target.endswith("-runtime"):
                expected = {key: f"synthetic-{key}" for key in
                            ("nanomdm-api-key", "nanodep-api-key", "scep-challenge", "webhook-hmac-key")}
                expected.update({"push-topic": "", "enroll-token": ""})
            elif target.endswith("-scep-ca"):
                expected = {"ca.pem": "synthetic-scep-ca-cert-pem", "ca.key": "synthetic-scep-ca-key-pem"}
            else:
                assert target.endswith("-assets")
                expected = {"bootstrap.pkg.b64": ""}
            wait_for(f"rendered MDM Secret {target}", lambda: secret_equals("mdm", target, expected))
            passed(f"production: rendered MDM {target} dataFrom/template Secret values match exactly")

    # Use only the real item policy and binding, not stand-ins for other APIs.
    policy_name = "tuist-ci-externalsecret-items"
    policies = [doc for doc in manifest("infra/k8s/mgmt/ci-deployers.yaml", environment)
                if doc["kind"] in ("ValidatingAdmissionPolicy", "ValidatingAdmissionPolicyBinding")
                and doc["metadata"]["name"] == policy_name]
    assert len(policies) == 2
    apply(policies)
    # Deliberately remove RBAC from this test so a deny must come from admission.
    apply({"apiVersion": "rbac.authorization.k8s.io/v1", "kind": "ClusterRoleBinding",
           "metadata": {"name": "integration-admission-only"},
           "roleRef": {"apiGroup": "rbac.authorization.k8s.io", "kind": "ClusterRole", "name": "cluster-admin"},
           "subjects": [{"kind": "Group", "apiGroup": "rbac.authorization.k8s.io", "name": "integration-app-deployers"}]})
    for name, (app, item, workflow) in mapping.items():
        identity = ["--as=integration-app", "--as-group=integration-app-deployers",
                    f"--as-group=github-actions:workflow:{workflow}.yml"]
        # Pulse CI may only own pulse* Secrets in observability.
        prefix = "pulse-" if app == "observability" else ""
        own = external_secret(app, f"{prefix}admission-own-item", name, f"{item}/password", "")
        attempt = external_secret(app, "admission-token", name, "ESO_SERVICE_ACCOUNT_TOKEN/credential", "")

        def admission_denied():
            result = kc(*identity, "create", "--dry-run=server", "-f", "-", data=json.dumps(attempt), check=False)
            return result.returncode != 0 and policy_name in result.stderr and "denied request" in result.stderr

        wait_for(f"{app} real deployer token admission denial", admission_denied)
        kc(*identity, "create", "--dry-run=server", "-f", "-", data=json.dumps(own))
        del attempt["spec"]["data"]
        attempt["spec"]["dataFrom"] = [{"extract": {"key": "ESO_SERVICE_ACCOUNT_TOKEN"}}]
        assert admission_denied(), f"{app}: token dataFrom admitted"
        passed(f"{environment}: {workflow} may request its item but not token data or dataFrom (real admission)")

    # OnChange rotation needs a change to the ES, not a periodic refresh. The
    # declared Merge/Retain contract is checked above; exercise rotation and
    # removal as well, without pretending envtest runs a garbage collector.
    for name, store in stores.items():
        rotated = tokens[name] + "_rotated"
        for entry in store["spec"]["provider"]["fake"]["data"]:
            if entry["key"] == "ESO_SERVICE_ACCOUNT_TOKEN/credential":
                entry["value"] = f" {rotated}\n"
        apply(store)
        sync = next(doc for doc in syncs if doc["spec"]["secretStoreRef"]["name"] == name)
        sync["metadata"]["annotations"] = {"integration.tuist.dev/rotation": "synthetic-second-version"}
        apply(sync)
        expected = {"token": rotated, "preserved": "synthetic-unrelated-key"}
        ref = references[name]
        wait_for(f"{name} OnChange token rotation", lambda: secret_equals("onepassword", ref["name"], expected))
        kc("-n", "onepassword", "delete", "externalsecret", sync["metadata"]["name"], "--wait=false")
        secret = json.loads(kc("-n", "onepassword", "get", "secret", ref["name"], "-o", "json").stdout)
        assert decoded(secret) == expected and not secret["metadata"].get("ownerReferences"), name
        passed(f"{environment}: {name} rotates on ES change and leaves an unowned retained token Secret")

    # Mutation control: deliberately widen ONLY the disposable store, never the
    # manifest on disk. The SAME denial assertion must reject a real leaked
    # Secret; its expected namespace is still taken from the independent map.
    name = "onepassword-observability"
    conditions = copy.deepcopy(stores[name]["spec"]["conditions"])
    kc("patch", "clustersecretstore", name, "--type=json", "-p", json.dumps([
        {"op": "add", "path": "/spec/conditions/-", "value": {"namespaces": ["untrusted-app"]}}]))
    mutation = external_secret("untrusted-app", "widened-condition-control", name)
    apply(mutation)
    wait_for("widened store really leaks synthetic data", lambda: secret_equals("untrusted-app", "widened-condition-control", {"value": values[name]}))
    try:
        check_probes([mutation], mapping, values)
    except AssertionError as error:
        assert "unauthorized Secret materialized" in str(error), str(error)
        passed(f"{environment}: deliberately widened namespace is caught by the independent access assertion")
    else:
        raise AssertionError("widened-condition mutation escaped the namespace checks")
    kc("patch", "clustersecretstore", name, "--type=merge", "-p", json.dumps({"spec": {"conditions": conditions}}))

print(f"PASS: {checks} integration checks; seven store instances, real ESO reconciliation and admission; synthetic provider data only")
PY
