# Community notifications

`workflows/community-notifications.yml` posts newly opened issues and pull
requests in `tuist/tuist` to `#support` in the Tuist Company Slack workspace
through the existing GitHub Notifications app's incoming webhook. An issue goes
to the Amp Support Space when a maintainer asks for it (below).
Draft PRs are included. Edits, pushes, comments, reopening, and marking a PR ready
do not send another notification. This is an intake feed; GitHub remains the
place to assign, review, and close work. It does not backfill existing items.

## Amp Support Space intake

To have Amp investigate an issue, read it, then add the `agent:investigate`
label (exactly that, in lowercase; create it if the repository lacks it). The
workflow checks that the person who added the label is in
`@tuist/company` or `@tuist/external` and sends the issue to the listener,
`.amp/plugins/github-community-issues.ts`, which runs in the
[Community issue intake](https://ampcode.com/threads/T-01a283e6-ac1c-754a-a23f-a3de18e3b6a5)
thread. That thread starts one support thread per issue, or reuses an existing
one, in the Support Space.

An outsider opening an issue never starts an agent, and must not. The support thread's orb
pushes to GitHub as the listener's owner, a repository admin whose direct pushes
to `main` bypass the pull request rule, and Amp has no per-thread read-only mode. The prompt tells the agent to
treat the issue as untrusted, but only the label keeps an outsider from
starting one. The check is on who added the label because issue forms add
labels for any author and triage collaborators can add any label. When someone
else added it, the run warns and does nothing; a staff member removes the label
and adds it again. Agents must never add it: they act as a staff member.

The request is a GitHub-format `issues` event signed
with `X-Hub-Signature-256`; the URL and secret are read from 1Password
(`cache` vault, `AMP_SUPPORT_WEBHOOK_URL` and `AMP_SUPPORT_WEBHOOK_SECRET`) with
`CACHE_OP_SERVICE_ACCOUNT_TOKEN`. The listener remembers each issue number, so
rerunning the workflow does not start a second investigation. Archiving the
listener thread stops intake; Slack cards are not affected.

The listener quotes the title so it cannot close its quotes. A synthetic test
delivery sets `"test": true` in the signed body; the workflow never sends it, so
no title can turn a real request into a test.

Before restoring an archived listener or repairing its 1Password items, update
that thread's checkout to `main` and reload its plugins. Do not rerun issue runs
from before December 23, 2026: a rerun uses the old workflow, which asked an old
listener to start an agent for any community issue.

## Author filtering

For Slack cards, the workflow checks the issue/PR author, not the event sender. It excludes:

- GitHub accounts of type `Bot` and logins ending in `[bot]`.
- Members of `@tuist/company` (employees) or `@tuist/external` (contractors).

Team membership is fetched with pagination for each event. Keep those teams up
to date during onboarding/offboarding. Update `botLogins` in
`scripts/community-notifications.cjs` when adding automation that uses a normal
GitHub account. Repository association and write access are deliberately not
used as employment signals: community contributors can have either.

A missing token, inaccessible team, or GitHub API failure fails the workflow
instead of treating an unknown membership as a community author.

## Activation

The `#support` webhook secret and both staff-team lookups were verified in
[setup run 35845427668](https://github.com/tuist/tuist/actions/runs/35845427668)
on September 23, 2026, including receipt of a clearly marked Slack test card.
Automatic intake starts when the notification workflow reaches the default
branch. The temporary setup workflow was removed after verification.

1. Create an incoming webhook for `#support` (`C0BSD8790F5`) in Tuist Company
   (`T061C1JGAHH`) using the existing GitHub Notifications app (`A0B2Z862NA1`).
   The webhook determines the destination and the app's display identity.
2. Store the webhook URL in the repository Actions secret
   `COMMUNITY_SLACK_WEBHOOK_URL`. Do not commit it or put it in an issue/PR.
3. Verify the Tuist CI GitHub App (`vars.TUIST_CI_APP_CLIENT_ID`,
   `secrets.TUIST_CI_APP_PRIVATE_KEY`) can list members of both teams. It needs
   organization **Members: read** permission; the repository's default
   `GITHUB_TOKEN` cannot provide that access.
4. Merge the workflow into the default branch. Check repository/organization
   Actions event policies permit this `pull_request_target` workflow; GitHub
   may block that event by default. Retain protections on other workflows.
5. Verify a real community issue and fork PR each produce a Slack card, and an
   employee/contractor contribution is skipped. Check the workflow run logs
   when a card is missing. A missing webhook fails eligible notifications.

On September 23, 2026, the organization Actions policy page showed no configured
policies and warned that GitHub's default public-repository restriction on
`pull_request_target` will be enforced on November 2, 2026. Before that date,
configure an applicable event policy allowing this workflow's `issues` and
`pull_request_target` events, scoped to `tuist/tuist` and
`.github/workflows/community-notifications.yml`. Retain restrictions on other
workflows. Recheck the effective policies when changing this configuration.

The PR trigger is `pull_request_target` so fork events can access the webhook.
Checkout is pinned to the trusted event SHA and restricted to `.github/scripts`;
it must never load the PR head, merge commit, or contributor-provided code.
Titles are passed as JSON/plain text, never interpolated into executable code
or Slack markdown. No issue bodies are sent, and link unfurls are disabled.

After correcting a failed run, rerun it in Actions. Rerunning a successfully
delivered event may create a duplicate Slack message: this workflow has no
persistent delivery ledger. Disable the workflow to stop delivery. Rotate the
webhook secret if the destination changes or the URL is exposed.

## Local validation

```sh
node --test .github/scripts/community-notifications.test.cjs
node --test .github/scripts/amp-listener-prompts.test.mjs
actionlint .github/workflows/community-notifications.yml
```

References: [GitHub privileged PR event guidance](https://docs.github.com/en/actions/reference/security/securely-using-pull_request_target),
[Slack incoming webhooks](https://docs.slack.dev/messaging/sending-messages-using-incoming-webhooks/).
