# Atlas domain security alerts in Amp

Delivery is off by default. Each verified alert starts one conversation in an Amp Space. The receiver reads the domain through Atlas MCP and passes on its last two checks. The conversation's agent says what changed, suggests a next step and mentions the chosen people. Evidence can quote pages a third party controls, so that agent has no tools.

## Set up the portfolio

Start at **Admin → Domain security** or use `save_domain_security` with `admin:read` and `admin:write`. Enter owned names first. Choose `parked` for domains that must not send or receive mail, `mail` for active mailboxes with known DKIM selectors, or `web` for a site without an MX requirement. Set the redirect target to a hostname to check the first HTTPS response at both the apex and www. A parked domain without a target has no HTTPS check. Neither Atlas nor the receiver writes DNS or changes a registrar setting.

Record auto-renewal from the registrar and supply an expiry date as a fallback. Public RDAP takes precedence for two-label names under .ai, .app, .com, .dev, .net, .org and .work. Reconcile the portfolio with the registrar after purchases and renewals. Require hardware security keys for registrar admins at the identity provider, keep a separate recovery key, and verify transfer locks, recovery contacts and billing. Atlas cannot attest to these controls.

Use `watch_domain_brand` once per brand, for example Tuist, Luft, Kura or Condukt. It adds up to 32 common suffix and spelling variants, skipping existing names including paused monitors. Add other names individually with `watch`. This samples exact names through RDAP, crt.sh and public HTTPS. It cannot find every registration or every certificate. Unknown results can reflect unsupported registries, unavailable services or a site without public HTTPS.

`list_domain_security` shows the portfolio. `scan_domain_security` queues a fresh check by ID. Daily scans start at 05:15 UTC. Atlas compares the monitored DNS policies, MX and DNSKEY evidence, not every zone record. It alerts on new findings, changes, recovery and entry into the 90, 60, 30, 7 and 0 day expiry bands. Expiry alerts cover only domains whose auto-renewal is recorded as off or unknown, so keep that field in step with the registrar. Restricted daily and weekly company briefs can include active risks. Pausing a monitor stops future checks and retains its history. Observations have no automatic expiry. `get_domain_security` returns ten per page. Treat public excerpts as untrusted and potentially personal. Keep credentials and private documents out of the reference fields.

## Review an alert

1. For an owned domain, compare the snapshot with authoritative records and the registrar. Check the parent DS before changing DNSSEC. For DMARC, verify there is exactly one policy, review aggregate reports for legitimate senders and verify SPF or DKIM alignment before moving from monitoring to quarantine and then rejection. Rerun the check after propagation.
2. For a third party, compare registration dates with trademark priority and first use. Record trademark certificate references and the dispute status on the monitor. Preserve the original pages, screenshots, timestamps, headers and registry responses separately. Atlas stores a page digest and bounded excerpts, not a complete legal archive.
3. Escalate active abuse to the security and legal owners. Have counsel review confusing similarity, rights or legitimate interests, and bad-faith registration and use before a UDRP filing. Check the applicable registry policy. Obtain approval before contacting anyone, submitting an abuse report, filing a complaint or negotiating a purchase. Review Trademark Clearinghouse eligibility with counsel for new suffix launches; it does not block every conflicting registration.

## Turn on alerts

1. Choose an unarchived Orb thread in this repository to receive the webhook. It only forwards alerts. Its owner must be a member of the Space and needs Atlas MCP with `admin:read`. Confirm who can see the Space, because they can read the evidence summaries.
2. Generate 32 random bytes encoded as 64 hex characters. Set them as `ATLAS_DOMAIN_SECURITY_WEBHOOK_SECRET` in the owner's Amp secrets and refresh the Orb processes.
3. Ask the thread to run `atlas_domain_security_listen` with a `route`: the Space's thread ID in `space` and the workspace user IDs to mention in `members`. Use **Copy Atlas domain security webhook URL** to copy the address.
4. In production, an operator creates `atlas-domain-security-webhook` in the `atlas-k8s-production` vault with that `url` and the same `secret`. Only then map `ATLAS_DOMAIN_SECURITY_WEBHOOK_URL` and `ATLAS_DOMAIN_SECURITY_WEBHOOK_SECRET` under `externalSecrets.items` in the managed overlay. A missing field blocks reconciliation of the entire `atlas-app` Secret.

Never put the URL, signing secret or signatures in chat, source control, tickets or logs.

## Delivery and troubleshooting

Each check sends at most one alert, for its most urgent event: a new threat, a failed check, an expiry band, a DNS change, then a recovery. The evidence history keeps every event. A lookup that returns no result for a watched domain keeps the previous state and sends nothing.

Atlas sends only `event_id` and `domain_id` UUIDs and a `kind` of `threat`, `expiry`, `dns_changed`, `check_failed` or `recovered`. `Idempotency-Key` is the event ID. `Atlas-Signature` is `t=<Unix seconds>,v1=<lowercase hex HMAC-SHA256 of timestamp.rawBody>`. The receiver allows five minutes of clock skew against Amp's receipt time and ignores malformed or unsigned requests.

An accepted POST does not mean the review completed. Amp retries handler failures for up to an hour. The receiver remembers the last 2,000 event IDs in the Orb and checks recent messages for interrupted deliveries. Delivery is at least once. If messages are missing, check the thread status, matching signing secrets, clock skew and Orb processes. If a review cannot read the domain, check the owner's Atlas MCP connection and `admin:read` permission.

The plugin restores the opt-in from `~/.amp-atlas-domain-security/listening` on reload. Run the tool again in the same thread to recover the copy button. Archiving the thread returns HTTP 404 for new deliveries and pauses queued events until restoration. To stop delivery, remove the Atlas URL from all replicas and archive the thread. To move the receiver, opt in from the new thread and replace the URL. Rotate the signing secret when changing owners.
