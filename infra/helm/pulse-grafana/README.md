# Staging Pulse Grafana

A private Grafana for reading staging's Pulse data. It does not replace Grafana
Cloud's sources or alerts.

The dedicated upstream plugin supports SQL logs and trace waterfalls but is
unsigned and cannot run on Grafana Cloud. This chart pins v3.0.4 and verifies the
release archive SHA256 before installing it into this Grafana only. A separate
built-in Prometheus source queries `/v1/prometheus`. Both sources authenticate as
the read-only `dashboard` user, database `public`.

## Prerequisites and deployment

Deploy only to staging, namespace `observability`, after Pulse's ESO-backed
dashboard identity and ingestion gateway have been qualified. ESO
reads the staging store's existing `PULSE_TOKEN/password` directly into a dedicated
Secret. Neither Helm nor an agent needs its value. The environment interpolation
uses `$PULSE_DASHBOARD_PASSWORD`, not `${...}`, to preserve literal dollar
signs in a password. Token changes require a coordinated Grafana/backend rollout;
there is no agent-driven rotation or Secret read.

The parent deployment workflow should run:

```sh
helm upgrade --install pulse-grafana-staging infra/helm/pulse-grafana \
  --namespace observability --wait --timeout 5m
```

No public Ingress, Funnel, load balancer, or anonymous Grafana login is created.
Tailscale Ingress serves `https://pulse-grafana-staging.taild6d7bb.ts.net` to
authorized tailnet users. Tailscale Serve strips incoming identity headers and
injects `Tailscale-User-Login`; Grafana's auth proxy creates Viewer accounts only.
A NetworkPolicy admits port 3000 only from this Ingress's operator-managed proxy
pod in `tailscale-operator`, not other pods or tailnet clients. Verify the live
proxy labels match the policy before declaring the identity boundary working.
Existing tailnet ACLs govern who may reach the device; no ACL change is included.
Do not enable Funnel or share this device with external users.

The local SQLite database is disposable. Datasources and the four-panel home
dashboard are provisioned from source; no saved operator dashboards or alerts
are stored here. Viewer exploration is enabled, but dashboard saving, source
editing, and admin/password login are not. No ServiceAccount token is mounted.

## TLS to Pulse

Both sources reach Pulse over plaintext `http://` on port 4000 by default.
`pulseTLS: true` moves them to `https://` on the same port once Pulse serves TLS
there (infra/helm/pulse `tls.mode` serve). It verifies Pulse against `ca.crt` of
Pulse's serving Secret (the CA that signed what Pulse serves now), passed as
`$PULSE_CA_CERT`, and nothing else. The chart fails closed: it reads Pulse's
Certificate `pulse-tls` with `lookup` (the deployer may read Certificates but
not Secrets here) and renders TLS only when it is Ready. Against a cluster where
it is not, the render fails rather than send the dashboard password in
plaintext; set `pulseTLS: false` to stay on `http://` on purpose. Without a
cluster (`helm template`, CI) the render is the plaintext one, byte for byte.

The SQL plugin verifies the certificate against its `host` setting as given, so
the TLS source sets a bare host name and port rather than a URL. Key exchange:
Grafana's Prometheus source (Go 1.27) offers `X25519MLKEM768`, which Pulse's
rustls picks. The pinned SQL plugin v3.0.4 is built with Go 1.23 and offers only
the withdrawn `X25519Kyber768Draft00` draft beside `X25519`, which rustls does not
implement, so that link gets `X25519` until upstream builds with Go 1.24 or later.

Environment variables do not follow the Secret: the pod restarts on each deploy
after `pulse-tls` renews (its revision is a pod annotation). Pulse's CA lasts ten
years, so a renewal from the same CA never breaks the running pod.

The revert needs no deploy and survives later ones. An init container
provisions the TLS sources unless the operator-owned ConfigMap
`pulse-grafana-staging-overrides`, which the chart never renders, sets
`PULSE_TLS_OVERRIDE` to `off`:

```sh
kubectl -n observability create configmap pulse-grafana-staging-overrides --from-literal=PULSE_TLS_OVERRIDE=off
kubectl -n observability rollout restart deployment/pulse-grafana-staging
```

Delete the ConfigMap and restart again to undo it. By deploy, `pulseTLS: false`
reverts it.

`test_chart.py` covers the plaintext and TLS renders and the override; its
lookup tests need a disposable K3s (`TUIST_HELM_TEST_UPGRADE=1`).

## Checks

Run `python3 infra/helm/pulse-grafana/test_chart.py` (Helm and PyYAML required).
This checks rendering and the staging, secret-reference, network and datasource
contracts. It does not prove live networking or plugin queries.

Run the read-only live check from an authorized tailnet device:

```sh
python3 infra/helm/pulse-grafana/check_live.py \
  https://pulse-grafana-staging.taild6d7bb.ts.net
```

It requires nonempty metrics, logs and spans within the last 15 minutes and
checks both authenticated sources, Viewer role and trace waterfall fields.
Local synthetic verification against real Grafana and Pulse qualifies
queries and rendering only, not live staging ingestion or the Tailscale identity boundary.

After deployment, verify all of these through the actual tailnet URL:

- No injected identity: unauthenticated API requests are rejected.
- Authenticated user is Viewer, never Admin; source settings remain non-editable.
- Both `/api/datasources/uid/<uid>/health` checks pass.
- `pulse-staging-metrics`: a real `up` instant/range query returns samples.
- `pulse-staging-sql`: bounded real log and span queries return frames; trace
  waterfall returns the selected trace, timestamps and measured duration.
- A harmless CREATE attempt through this datasource is rejected by Pulse's
  read-only identity. If it succeeds, stop qualification; do not widen access.
- The home dashboard renders metrics, logs, recent spans and selected trace;
  reload it and check that data is still queried, not a cached picture.
- Existing Grafana Cloud source/alert configuration remains unchanged.

Empty frames or a healthy `/api/health` alone are not proof of integration.
Inspect actual query errors, frame schemas and returned sample identities.
