# Tailnet policy

[`acls.json`](acls.json) is the tailnet policy file. The
[Tailnet policy workflow](../../.github/workflows/tailscale-policy.yml) keeps
the live policy in step with it:

- **Pull requests** validate the file and run its `tests` and `sshTests` on
  Tailscale's side (`/acl/validate`), using a read-only identity.
- **A merge to main** queues an apply in the `tailscale-policy` GitHub
  environment. It runs only after a required reviewer approves it, then
  replaces the live policy with the file, guarded by the live policy's ETag.
- **Every hour** a drift check compares the live policy with main and fails
  when they differ.

Policies are compared as plain JSON, so comments and formatting are never
drift. Until the identities below exist, every job except the script tests is
skipped and the file is still pasted into the admin console by hand.

## Why it is gated

The `policy_file` scope covers the whole file, and the file decides far more
than kubectl. Whoever can apply it can open the production database poolers,
ClickHouse, the minis and the racks to any device; widen what every existing
credential may join as through `tagOwners`; take routes through
`autoApprovers`; turn on Tailscale SSH from a tag, which is root on the
xcresult VMs; or cut the paths the fleet depends on. Treat the write identity
as network-level admin of production.

The workflow, the script and the file all come from the commit being applied,
so none of them is a control. The controls are settings outside the
repository:

- the `tailscale-policy` environment's rules: required reviewers, prevent
  self-review, main only, admins cannot bypass;
- the write identity's claim rules in Tailscale, which only that environment's
  job from this workflow on main satisfies;
- the console lock, which stops edits that bypass the review.

**A person approves every apply, never an agent.** An agent working for a
reviewer can reach GitHub with that reviewer's credentials, so nothing
technical stops it from approving. The rule is the same as for `/elevate` in
[`infra/AGENTS.md`](../AGENTS.md#cluster-access-for-agents): agents may
propose a policy change and wait, and must never approve the deployment, change
the environment's rules or dispatch an overwrite.

The repository is public, so Actions logs are too. The script never prints the
live policy, which during an incident can hold an edit main does not.

## Setup (people, once)

1. **Read identity.** Admin console → Settings → Trust credentials →
   Credential → OpenID Connect, issuer GitHub Actions:
   - subject `repo:tuist/tuist:*`
   - custom claim `repository_id` = the ID `gh api repos/tuist/tuist --jq .id`
     prints
   - scope `policy_file:read`, nothing else

   Same-repository branches can mint it and could print the live policy in a
   public log, which is why it stays read-only and why the policy holds no
   secrets.
2. **Environment.** Repository settings → Environments → `tailscale-policy`:
   - deployment branches: `main` only
   - required reviewers: people who are already Tailscale Owners or Admins
   - prevent self-review: on
   - allow administrators to bypass: **off**
3. **Write identity.** Another OpenID Connect credential, issuer GitHub Actions:
   - subject `repo:tuist/tuist:environment:tailscale-policy`
   - custom claims `repository_id` = as above, `ref` = `refs/heads/main`,
     `job_workflow_ref` =
     `tuist/tuist/.github/workflows/tailscale-policy.yml@refs/heads/main`
   - scope `policy_file`, nothing else
4. **Repository variables** (not secrets; neither value is sensitive):
   `TAILSCALE_POLICY_READ_CLIENT_ID`, `TAILSCALE_POLICY_READ_AUDIENCE`,
   `TAILSCALE_POLICY_APPLY_CLIENT_ID`, `TAILSCALE_POLICY_APPLY_AUDIENCE`.
   The read pair alone turns on validation and the drift check.
5. **First apply.** Wait until the drift check passes, or paste main's file one
   last time, then dispatch the workflow on main and approve it. It should
   report nothing to apply.
6. **Lock the editor.** Settings → Policy file management → Prevent edits in
   the admin console, with this file's GitHub URL as the external reference.

## Reading the checks

- **Drift: behind main.** The live policy is an older committed version: an
  apply is waiting for approval, or was rejected. Approve the waiting run, or
  dispatch the workflow on main.
- **Drift: matches no committed version.** Someone edited the policy in the
  console. Commit the same change to `acls.json`. The apply refuses to run
  until then, so the edit is not lost.
- **Apply: main has a newer file.** The run was approved after a later change
  merged. Approve the run for main's latest change instead.

## Break-glass during an incident

Edit the policy in the admin console with **Edit anyway**. It takes effect at
once. The drift check then fails and every apply refuses to overwrite the
edit, until the same change is committed to `acls.json` and merged. If the
console edit must be thrown away, dispatch the workflow on main with
`overwrite_console_edits`, which still needs a reviewer's approval.

Rollback is a revert merged like any other change, or the console for speed.

## Not covered by the tests

Tailscale's test engine does not resolve `autogroup:*`, so the grants for
people (Talos, MDM, Omada, rack and fleet SSH, staging kubectl) have no tests
and are checked only by the reviewer.
