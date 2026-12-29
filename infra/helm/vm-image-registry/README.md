# VM image registry

A private OCI registry for the macOS VM images that contain Xcode
(`tuist-runner`, `macos-tahoe-xcode`, `tuist-xcresult-processor`). Apple's
Xcode agreement does not allow hosting Xcode on a public server, so these
images move off public ghcr.io packages and into a bucket only our hosts
can read.

It runs [distribution](https://distribution.github.io/distribution/) on a
private Tigris bucket, as two Deployments:

- **read**: read-only, no authentication, exposed only on the tailnet: as
  the Tailscale Service `svc:<read.tailnet.hostname>` on the `tailnet-ingress`
  ProxyGroup (staging), or as a standalone proxy device with its own tag on a
  ClusterIP Service when `read.tailnet.proxyGroup` is empty (production, whose
  rack storage nodes run Cilium, which takes over a LoadBalancer's tailnet
  address; see `templates/registry.yaml`). The tailnet ACL
  (`infra/tailscale/acls.json`) decides which hosts may pull. Blob requests
  get a 307 to a signed Tigris URL, so layers go from Tigris straight to the
  host; only manifests cross the tailnet. Tart and zot both follow the
  redirect.
- **write**: ClusterIP, reachable only by pods in the namespace labelled
  `tuist.dev/vm-image-registry-writer=true`, such as the copy Job of
  `vm-registry-deployment.yml`.

Image paths keep their ghcr.io repository (`tuist/tuist-runner@sha256:…`),
so tart-kubelet's `--image-mirror ghcr.io=http://<host>:5000` finds them
under the same name.

## Provision before installation

Per environment, done once by a person:

1. Create a private Tigris bucket `tuist-vm-images-<env>`.
2. Create an access key with Editor on that bucket only and store it in
   1Password vault `tuist-k8s-<env>` as item `VM_IMAGE_REGISTRY_S3`, with
   fields `access_key_id` and `secret_access_key`.
3. Apply the namespace and deployer binding
   (`infra/k8s/mgmt/ci-deployers-<env>.yaml`, through
   `ci-deployers-apply.yml`) and re-apply the `onepassword` ClusterSecretStore
   (`infra/k8s/mgmt/bootstrap/onepassword-secretstore.yaml`) so the namespace
   may read the vault.
4. Merge the tailnet grant and either the Service auto-approval or, for a
   standalone device, the tag owned by the operator's tag in
   `infra/tailscale/acls.json` (`tailscale-policy.yml`).

Then run `vm-registry-deployment.yml` for the env (a push to `main` deploys
staging only), with `copy_images` or `runner_image_release` to fill the
registry.

Each runner-image release copies its `-stacked` tags into the staging and
production registries: `runner-image-release.yml`'s `mirror` job calls
`vm-registry-deployment.yml` with `runner_image_release`. The copy keeps the
tags, so the registry holds what the rack's zot prewarm asks for. A failed copy
fails that job; rerun it, or dispatch `vm-registry-deployment.yml` with the
release.

## Checks

```sh
python3 infra/helm/vm-image-registry/test-chart.py   # needs PyYAML
```

From a host the ACL allows:

```sh
curl -fsS http://<read.tailnet.hostname>:5000/v2/tuist/tuist-runner/tags/list
```
