---
{
  "title": "GitLab CI",
  "titleTemplate": ":title · CI providers · Runners · Features · Guides · Tuist",
  "description": "Run GitLab CI jobs on Tuist Runners with machine selection through pipeline tags."
}
---
# GitLab CI {#gitlab-ci}

Your pipelines stay in GitLab. Tuist provides an isolated Linux or macOS machine for each job and reports its logs and outcome to GitLab and the Tuist dashboard. GitLab 19.3 or newer is required. GitLab.com and self-managed instances reachable over public HTTPS are supported.

1. **Create a GitLab runner.** In your project's **Settings → CI/CD → Runners**, create a project runner. You can also use a group runner. Add all the Tuist profile labels you want to use as runner tags, for example `tuist-linux` and `tuist-macos`, and disable **Run untagged jobs**. Keep the authentication token GitLab shows, which starts with `glrt-`. You do not need to install a runner on your own machine.
2. **Connect once in Tuist.** In **Settings → Integrations**, choose **Connect** on the GitLab CI card. Enter your GitLab URL and runner authentication token. The connection can serve jobs using different profiles. Tokens are stored encrypted and are never displayed again. Optionally, add an API access token so that merge request pipelines can save cache volumes; see [Merge request pipelines](#merge-request-pipelines).
3. **Choose the machine in each job.** Set exactly one <.localized_link href="/guides/features/runners/profiles">Tuist profile label</.localized_link> in the job's `tags`. Other tags are allowed, provided the registered GitLab runner also has them:

   ```yaml
   # .gitlab-ci.yml
   linux-check:
     tags: [tuist-linux]
     script:
       - uname -a

   test:
     tags: [tuist-macos]
     script:
       - tuist test
     retry:
       max: 2
       when: runner_system_failure
   ```

4. **Push and watch.** Tuist starts polling within a minute. Jobs appear under **Runners**, with a link back to the GitLab job, logs and machine metrics. GitLab receives logs while the job runs; Tuist receives the masked log when it finishes.

Tuist reads `CI_JOB_TAGS` from each assignment and resolves the profile within the connected Tuist account. It does not infer the machine from `CI_RUNNER_TAGS` or use a default profile. Missing, unknown, or multiple Tuist profile tags fail the acquired job with an explanation in its GitLab log. Do not override `CI_JOB_TAGS` in your pipeline variables.

## Execution environment {#execution-environment}

Jobs use GitLab's **shell executor** inside an isolated machine. Checkout, CI variables, `before_script`, `script`, `after_script`, artifacts and cancellation are handled by GitLab Runner. The pipeline's `image:` and `services:` settings do not configure this shell environment; use tools installed on the <.localized_link href="/guides/features/runners/profiles">runner image</.localized_link> or install them in your script.

The reusable runner authentication token stays on the Tuist server. Machines receive credentials for their assigned job only. Cache-signing grants are currently withheld for GitLab jobs. Custom Linux cache volumes verify job identity and save permission through GitLab’s API; overridable CI variables do not establish trust.

GitLab marks a job as running, and starts its timeout, as soon as Tuist acquires it. While the jobs Tuist has already acquired use up your account's concurrency limit, further jobs stay pending in GitLab. An acquired job waits for a machine for up to its job timeout, at most 12 hours. If no machine becomes available by then, Tuist fails the assignment with `runner_system_failure`, and the retry policy above lets GitLab retry it. The same policy covers a lost runner machine.

## Rotating tokens and disconnecting {#rotating-tokens-and-disconnecting}

Update the connection's tokens and choose **Save changes** to rotate them. Leaving a token blank preserves the existing credential.

**Disconnect** stops acquisition and fails waiting assignments. Running jobs continue with their own credentials. If GitLab cannot be reached, Tuist retains the disabled connection while retrying the cancellation of waiting assignments. The connection is removed once those assignments have settled.

## Cache volumes {#cache-volumes}

Keep the Xcode, module and Gradle caches and other directories between jobs with <.localized_link href="/guides/features/runners/cache-volumes">cache volumes</.localized_link>. Add them after checkout and before the commands that use them. The Xcode cache volume keeps compilation outputs on the runner; to share them between runners and with developer machines, also <.localized_link href="/guides/features/runners/cache-volumes#xcode-remote-cache">turn on the remote Xcode cache</.localized_link>.

### Merge request pipelines {#merge-request-pipelines}

Push, schedule and web pipelines of the project save their changes to cache volumes. Merge request pipelines use the cache, and save their changes only when the connection has an API access token:

1. In GitLab, create a project or group access token with the **Reporter** role and the `read_api` scope. A group token covers every project in the group that runs on Tuist runners.
2. In **Settings → Integrations**, paste it into **API access token** on the GitLab CI card and choose **Save changes**.

Tuist then reads each merge request pipeline's merge request. Pipelines of merge requests opened from a branch of the project itself save their changes under the merge request's source branch, so the runner profile's <.localized_link href="/guides/features/runners/cache-volumes#choose-which-branches-save">branch settings</.localized_link> apply to that branch. Merge requests from forks never save.

A merge train pipeline also builds the merge requests ahead of its own, so it saves only when all of them come from the project. It saves nothing when it builds more than 10 merge requests, or on a fast-forward train when a merge request ahead of it or its own adds several commits without squashing them.

If Tuist can't read a merge request, the job still runs and uses the cache, but its changes are discarded.

## Sandbox prebuilds {#sandbox-prebuilds}

The same API access token lets Tuist prepare <.localized_link href="/guides/features/sandboxes#ready-macs">ready Macs</.localized_link> for your GitLab projects: it reads the `tuist.toml` of a project's default branch and clones it on the Macs that run its prebuilds. Add the `read_repository` scope to the token for that. See <.localized_link href="/guides/features/sandboxes#gitlab-repositories">GitLab repositories</.localized_link>.
