# Bitrise runner integration

`Tuist.Runners.Bitrise` runs builds of a customer's self-hosted Bitrise runner
pools on the shared fleet. A connection holds the workspace slug and an API
token; each pool binds a build `stack_identifier` to one Tuist profile and holds
that pool's intro secret.

- Customers connect with a Bitrise OIDC trust policy ID or an API token:
  `connect/3` reads the workspace from `GET /organizations` (a workspace token
  sees exactly its own), and a replacement credential must still see the
  connected workspace. A connection holds exactly one of the two; switching
  erases the other. With a policy, `Federation` signs an ES256 identity token
  as the account's issuer (`/oidc/accounts/<id>`, shared with Anthropic
  federation, own key purpose), `sub` `account:<id>:bitrise-runners`, and
  exchanges it at `app.bitrise.io/oidc/token`; the access token is cached on
  the node only. Whether Bitrise accepts a custom issuer is not yet verified
  against a real workspace. The settings card lists
  pools from `available-stacks` and falls back to a typed stack ID when Bitrise
  cannot be read.
- Bitrise has no per-build runner credential and no pool queue API. Demand comes
  from `GET /builds?owner_slug=<workspace>&status=0`: a build with no
  `started_on_worker_at` on a pool's stack is waiting for an agent.
- A pool's stack is `agent-pool-<pool uuid>`, listed by
  `GET /organizations/<workspace>/available-stacks` with the title
  `Self-Hosted Runner: <pool name>`. Build and app slugs are dashed UUIDs.
  `is_on_hold` stays false while a build waits for an agent, and
  `paging.total_item_count` is not reliable.
- The VM connects `bitrise-den-agent connect --single-task` with the pool's intro
  secret, passed as `BITRISE_DEN_AGENT_INTRO_SECRET`, never on the command line.
  The agent logs `Current task` the moment it is assigned a build, before the
  start hook runs; the runners latch their idle watchdog on that line. A
  SIGTERM makes it deregister ("Agent terminated") and exit 0, and an exited
  agent does not count against the workspace's runner limit. On Linux it needs
  iproute2 to find the default interface.
  Bitrise hands that agent any build of the pool, so the claim is GitHub-shaped:
  never treat the dispatched build as the one that ran. Bitrise and GitHub rows
  are not `assigned_job?` in `Tuist.Runners.serve_claim/2`.
- The binding comes from the Bitrise CLI's agent-mode `do_on_build_start` hook
  (`infra/runner-image/bitrise-hooks/build-start`, identical Linux copy). It
  posts the build slug with the Bitrise report token to
  `RunnerBitriseReportsController`, which goes through
  `Dispatch.record_execution/3`. A failing start hook fails the customer's build,
  so the hook must exit 0 on every path. A reported build no poll has seen is
  read from Bitrise and queued before it is bound; one on a stack the account
  did not connect is refused.
- The poller, not the VM, completes builds. A live row whose build left the
  unfinished listing is read once and completed with Bitrise's
  `started_on_worker_at`/`finished_at` as the billable window. Settlement runs
  on every pass, including while runners are disabled or the allowance is
  exhausted; only queueing stops then. A failed session write leaves the row
  for the next pass.
- A waiting build is queued even when its pool's shape exceeds the account's
  whole limit: it waits as withheld work and is claimed once the limit allows
  it. While the allowance is spent or runners are off, nothing is queued;
  the poll returns that reason so the connection keeps it as `last_error`,
  logs only when the error changes, and counts the builds on
  `tuist_runners_dispatch_refused_count`. Never let such a pass report
  success: the build sits on Bitrise with nothing else saying why.
- Bitrise report tokens authorize only the start report. They are not accepted
  by the log or finish endpoints.
- Jobs are trusted (`job_trusted?` true) and get the cache signing grant and
  shared cache volumes. There is no fork detection: the agent takes any build of
  the pool, so a claim-time check could not cover the build that runs. The setup
  guide limits the integration to private repositories instead.
- Logs are not ingested; the dashboard links to the Bitrise build.
- Pools should be dedicated to Tuist. Builds that a non-Tuist agent of the same
  pool takes leave a Tuist VM idle until the watchdog stops it.
- Tests use synthetic tokens and stubbed `Client` calls. Never use a customer's
  Bitrise credentials for local validation.
