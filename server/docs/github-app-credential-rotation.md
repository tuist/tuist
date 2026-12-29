# Rotating Tuist's github.com App credentials

The github.com App that `tuist.dev` installs is configured through environment
variables (`TUIST_GITHUB_APP_*`, read in `Tuist.Environment`). In the managed
environments, `server.config.github.managedSecrets` makes External Secrets sync
them from the `GITHUB_APP` item in each environment's `tuist-k8s-<env>`
1Password vault (fields in `infra/helm/tuist/values.yaml` under
`github.externalSecrets.app`; the private key is the `private-key.pem`
attachment). The server and processor Deployments read them through
`secretKeyRef`, so a pod only sees new values after it restarts.

Each step below changes a live system (the App's settings on GitHub, 1Password,
or a cluster rollout) and needs the usual approval. Do one environment at a
time, staging first, and check the item in each vault: an environment may use
its own App.

## Private key (no downtime)

GitHub Apps can hold several active private keys and accept a JWT signed by any
of them, so the overlap is on GitHub's side.

1. In the App's settings on github.com, **Generate a private key**. The old key
   stays active.
2. Replace the `private-key.pem` attachment of `GITHUB_APP` in the environment's
   vault.
3. Force the ExternalSecret to sync instead of waiting for its one-hour refresh,
   then confirm the cluster Secret's `app-private-key` changed (compare its
   `resourceVersion`, never print the value).
4. Restart the server and processor Deployments (a normal deploy, or a rollout
   restart). Pods still on the old key keep working during the rollout.
   Installation tokens are cached under a fingerprint of the key
   (`Tuist.GitHub.App`), so pods on the new key never reuse tokens minted with
   the old one, in Cachex or Redis.
5. Confirm a token mint with the new key: the GitHub card on an organization's
   integrations page lists repositories, or a PR comment or bundle check runs.
6. Delete the old key on GitHub. Tokens minted with it expire within the hour.

If the key leaked, do steps 1–6 back to back; deleting the old key before every
pod has restarted makes the remaining old pods fail to mint tokens until they
restart.

## Webhook secret (staged overlap)

GitHub signs with one configured secret. Tuist accepts the primary
`TUIST_GITHUB_APP_WEBHOOK_SECRET` and an optional additional secret until an
absolute UTC deadline. A pod restart does not extend that deadline.

1. Upgrade every serving replica to this version before starting rotation.
2. Generate the replacement in approved secret storage. Leave the primary
   unchanged. Configure `TUIST_GITHUB_APP_WEBHOOK_ADDITIONAL_SECRET` through
   `server.extraEnv` with a `valueFrom.secretKeyRef` to a separately managed
   Kubernetes Secret. Configure
   `TUIST_GITHUB_APP_WEBHOOK_ADDITIONAL_SECRET_EXPIRES_AT` as an ISO-8601 UTC
   timestamp covering the maintenance window. Existing 1Password items do not
   need new fields. Do not put plaintext secrets in Helm values or Git.
3. Roll out all webhook-serving pods and verify they accept both secrets.
   Only then change the secret in GitHub's App settings.
4. Store the replacement as the primary `webhook_secret` in `GITHUB_APP`, sync
   External Secrets, and restart all webhook-serving pods before the additional
   secret expires. During this rollout every pod accepts the replacement.
5. Remove the additional-secret environment variables and the temporary Secret
   after the rollout. No pod should retain the old primary.

If GitHub's response is uncertain, keep both values configured and reapply the
same replacement. If the deadline approaches, either finish promotion or extend
the deadline on every replica before it expires. Do not restore an old-only
configuration while GitHub may already sign with the replacement.

### Suspected compromise

Do not retain the compromised secret as an accepted overlap. Set only a new
primary, remove any compromised additional secret, and restart all serving
replicas; change GitHub to the new primary. Old pods still accept their old
environment until they stop, so env-configured revocation is not instantaneous
across the deployment. Prioritize removing those pods, accepting an interruption
in webhook delivery. Do not describe this as deploy-free revocation.

GitHub does not automatically redeliver failed webhooks. After recovery,
redeliver affected deliveries in the App's Advanced settings. Tuist's
`WebhookRedeliveryWorker` covers failed `workflow_job` deliveries; operators
must handle other events and verify the delivery outcomes.

## Client secret (no downtime)

The client secret is used for GitHub sign-in and the installation ownership
check (`Tuist.GitHub.InstallationAuthorization`). GitHub accepts every client
secret that exists on the App.

1. **Generate a new client secret** on GitHub.
2. Store it as `client_secret` in `GITHUB_APP`, sync, and restart the server.
3. Delete the old client secret on GitHub.

## GitHub Enterprise Server Apps

Apps registered through the manifest flow store their credentials per
installation. Organization admins rotate the private key and webhook secret
from the integrations page (`Tuist.VCS.rotate_github_app_private_key/2`,
`Tuist.VCS.rotate_github_app_webhook_secret/1`); see the GitHub integration
guide. Tuist does not store their client secret.

GHES rotations commit the replacement and a pending flag before calling GitHub.
Failures and process crashes leave that target available for **Retry update**
under **Couldn't confirm the secret update**. Tuist serializes mutations with a PostgreSQL row
lock and disables automatic HTTP retries for the update. Selecting **Revoke the
old secret immediately** in the rotation dialog removes the overlap before the
API call; **Revoke…** in the **Previous secret** row below the webhook secret ends an existing overlap after confirmation without
replacing the target. Verification reads
current GHES credentials from PostgreSQL on each delivery, so cached candidates
cannot revive revoked secrets. This adds one credential lookup per GHES delivery;
github.com candidate discovery retains its cache. Database outages fail closed.

Apply migrations before the code rollout, and finish upgrading all webhook
replicas before relying on immediate revocation. Older replicas can still accept
cached credentials and do not understand pending recovery. Do not roll back to
them during an unresolved rotation.

GitHub's secret setter has no conditional version/fencing parameter. A request
that GitHub continues processing after a lost connection can still finish late;
local locking cannot rule that out. Avoid starting another rotation while one
is unconfirmed. If deliveries fail after recovery, reapply the saved target and
verify a fresh GitHub delivery before ending the maintenance window. Rotate a
compromised private key at GitHub too; changing Tuist's copy does not revoke that
key or installation tokens already issued with it.
