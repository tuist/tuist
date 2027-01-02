---
{
  "title": "GitHub",
  "titleTemplate": ":title | Git forges | Integrations | Guides | Tuist",
  "description": "Learn how to integrate Tuist with GitHub for enhanced workflows."
}
---
# GitHub integration {#github}

Git repositories are the centerpiece of the vast majority of software projects out there. We integrate with GitHub to provide Tuist insights right in your pull requests and to save you some configuration such as syncing your default branch.

## Setup {#setup}

You will need to install the Tuist GitHub app in the `Integrations` tab of your organization:
![An image that shows the integrations tab](/images/guides/integrations/gitforge/github/integrations.png)

You can also install the app directly from GitHub. Log in to Tuist if needed, authorize the GitHub App so Tuist can verify your access to the installation, and choose the Tuist organization to connect. You must own the GitHub organization (or the personal GitHub account) where the app is installed. Only Tuist organizations you administer and your personal Tuist account are available. Tuist skips the chooser only when the app is installed on your personal GitHub account and your personal Tuist account is the only option. For a GitHub organization, Tuist always asks, even if your personal account is the only option. If your team's Tuist organization isn't listed, choose **Create an organization**, or ask one of its administrators to make you an admin. The list updates while the page is open, so the organization appears without starting over, as long as you choose it within ten minutes of returning to Tuist. When you start from Tuist, the organization is already selected and this step is skipped.

After that, you can add a project connection between your GitHub repository and your Tuist project:

![An image that shows adding the project connection](/images/guides/integrations/gitforge/github/add-project-connection.png)

Once the app is installed, you can also link a project without the dashboard:

- **CLI:** `tuist project repository connect owner/name`, and `tuist project repository disconnect` to remove the link.
- **REST API:** `PUT` and `DELETE` on `/api/projects/{account_handle}/{project_handle}/vcs-connection`.
- **Model Context Protocol:** the `connect_project_repository` and `disconnect_project_repository` tools.

The repository must be one the GitHub App installation can access, and the project adopts the repository's default branch. Account tokens need the `project:admin:write` scope.

> [!TIP]
> **IP allowlisting**
>
> If your GitHub organization uses [IP allow lists](https://docs.github.com/en/organizations/keeping-your-organization-secure/managing-security-settings-for-your-organization/managing-allowed-ip-addresses-for-your-organization) or your GitHub instance is behind a firewall, make sure to allowlist Tuist's <.localized_link href="/guides/server/network#outbound-ip-addresses">outbound IP addresses</.localized_link> so that the integration can communicate with your repository.

### GitHub Enterprise Server {#github-enterprise-server}

Tuist also integrates with self-hosted GitHub Enterprise Server (GHES) instances. In the GitHub integration card, switch to the **Enterprise server** tab, enter your GHES base URL (for example `https://github.example.com`), and click install.

Because GitHub Apps are scoped to a single GitHub instance, Tuist cannot reuse its github.com App on your GHES — instead, the install button takes you through GitHub's [App manifest flow](https://docs.github.com/en/apps/sharing-github-apps/registering-a-github-app-from-a-manifest): GHES walks your administrator through registering a fresh Tuist App on the instance, then hands the new App's credentials back to Tuist. Tuist stores those credentials encrypted per-installation and uses them for every API call, webhook signature, and link to your repositories from then on.

No additional Tuist server configuration is needed; the manifest flow generates and provisions everything automatically.

#### App permissions and webhook events {#github-app-permissions}

Tuist requires the following **repository permissions** for PR comments, bundle-size checks, and coverage checks:

| Permission | Access | Used for |
|---|---|---|
| Metadata (`metadata`) | Read-only | Basic repository metadata; required by GitHub for every App |
| Pull requests (`pull_requests`) | Read and write | Reading pull requests, including their head commit SHA, and listing, posting, and updating PR comments |
| Checks (`checks`) | Read and write | Creating and updating check runs, including bundle-size and coverage checks |
| Contents (`contents`) | Read-only | Reading commits and comparing them, for coverage checks and patch coverage in private repositories |

Tuist uses the `check_run` webhook event to handle the actions of bundle-size and coverage checks. The manifest flow configures this subscription automatically.

If your App was registered without **Contents**, private repositories get no coverage check or patch coverage, and **Project settings → Code coverage** says so while the coverage gate is on. Add the permission in the App's settings on your GitHub Enterprise Server instance, then accept it where the App is installed.

Apps registered before November 2026 also requested **Issues** (read and write), and the `Pull request` and `Issue comment` events. Tuist does not use them for reports and checks. You can remove them in the App's settings; removing permissions takes effect without reinstalling the App.

#### App permissions for Workflows {#github-app-workflows}

<.localized_link href="/guides/features/workflows">Workflows</.localized_link> need more than the manifest flow requests. Add these in the App's settings on your instance, then accept the new permissions where the App is installed:

- **Contents** (`contents`), read-only, if your App doesn't have it yet, to receive pushes and clone private repositories.
- The `Push` and `Pull request` events, which start runs.

#### Rotating credentials {#rotating-credentials}

Tuist stores the App's private key and webhook secret for your instance. An organization admin can replace both from the GitHub card on the organization's integrations page without reinstalling the App:

- **Private key:** In the App's settings on your GitHub instance, generate a new private key. Click **Replace private key…**, paste the downloaded PEM file into the dialog, and confirm. Tuist checks that GitHub accepts the key for the App before storing it. Then delete the old key in the App's settings. GitHub Apps can have several active keys, so nothing stops working between the two steps.
- **Webhook secret:** Click **Rotate webhook secret…** and confirm in the dialog. Tuist generates a new secret and sets it on the App through your GitHub API. By default, Tuist accepts deliveries signed with the previous secret for one more hour. If GitHub fails to confirm the update, the page shows **Couldn't confirm the secret update**. Click **Retry update** after checking the API connection. Tuist resends the saved replacement, including after a page reload; it does not restore the old configuration on an uncertain response.
- **Suspected webhook-secret compromise:** Select **Revoke the old secret immediately** in the rotation dialog before confirming. Tuist stops accepting the old secret without an overlap, even if GitHub cannot confirm the replacement. This can interrupt deliveries until you retry. To end an existing overlap without generating another secret, click **Revoke…** in the **Previous secret** row and confirm. GitHub does not automatically redeliver failed webhooks; redeliver affected deliveries from the App's Advanced settings after recovery.

Tuist does not store the App's OAuth client secret. You can delete client secrets in the App's settings.

For manual App setup on github.com with a self-hosted Tuist server, see <.localized_link href="/guides/server/self-host/server#platform-github-registering-the-app">the self-hosting guide</.localized_link>.

#### Separate browser and API URLs {#separate-browser-and-api-urls}

If engineers access GitHub Enterprise through an internal hostname while third-party services use an external proxy, configure both addresses before clicking install:

| Field | Example | Used by |
|---|---|---|
| **Server URL** | `https://github.internal.company.com` | Your browser, for App registration and installation, and links to GitHub from Tuist |
| **API URL** | `https://github-proxy.company.com/api/v3` | Tuist's servers, for the manifest-code exchange, access tokens, repository access, PR comments, and checks |

The API URL is the full REST API base URL, including `/api/v3` or the equivalent path exposed by your proxy. Tuist does not append `/api/v3` to an explicit API URL. Leave it empty if one hostname works for both your browser and Tuist; existing connections keep using `<Server URL>/api/v3`.

Both addresses must route to the **same GitHub Enterprise instance**. Your browser only needs to reach the Server URL, not the API proxy. Tuist's servers only need to reach the API URL, not the internal browser hostname.

For the external proxy:

- Use HTTPS with a certificate trusted by Tuist's servers and public DNS resolving to public IP addresses. API URL overrides do not bypass Tuist's private-IP/SSRF protections. The override must target your Enterprise instance, not `github.com` or a `*.github.com` endpoint.
- Allowlist every Tuist <.localized_link href="/guides/server/network#outbound-ip-addresses">outbound IP address</.localized_link>.
- Forward the REST API endpoints Tuist uses, including `POST /api/v3/app-manifests/{code}/conversions`, `POST /api/v3/app/installations/{installation_id}/access_tokens`, and repository API endpoints for comments and checks. These are GitHub's upstream paths; translate them if your proxy exposes a different prefix.
- Forward requests to GitHub without HTTP redirects or an interactive sign-in page. Tuist does not automatically follow Enterprise API redirects, so they cannot bypass public-IP checks. The manifest conversion endpoint must be reachable during setup, before Tuist has the App's credentials. GitHub Actions log downloads are an exception: Tuist follows signed archive redirects only over HTTPS, checks and pins every destination to a public IP, and does not forward the installation token.

GitHub may return pagination links using its internal hostname. Tuist rebases links from the configured GitHub instance onto the API URL, preserving your proxy's path prefix; links to unrelated origins are rejected.

Separately, GitHub must be able to deliver webhooks to `https://tuist.dev/webhooks/github` (or `/webhooks/github` on your self-hosted Tuist server). Engineers must be able to return to Tuist to complete the browser callbacks. The API URL does not change either destination.

Organization administrators can also change or clear the API URL on an existing Enterprise integration using **Save API URL** in the integration card. No App reinstallation or project reconnection is needed. Clearing it restores `<Server URL>/api/v3`. Saving validates the URL format, not proxy connectivity. Webhook processing may take up to one minute to use a changed address because installation lookups are cached; requests already in flight may still use the previous address.

> [!NOTE]
> **Enterprise plan only on the hosted Tuist server**
>
> On the hosted Tuist server (`https://tuist.dev`), the GitHub Enterprise Server integration is available exclusively to organizations on the **Enterprise** plan. Self-hosted Tuist deployments can use it on any plan.

## Pull/merge request comments {#pull-merge-request-comments}

The GitHub app posts a Tuist run report, which includes a summary of the PR, including links to the latest <.localized_link href="/guides/features/previews/xcode#pullmerge-request-comments">previews</.localized_link> or <.localized_link href="/guides/features/selective-testing/generated-xcode-project#pullmerge-request-comments">tests</.localized_link>:

Tuist updates one comment as results arrive. Gradle builds appear separately for each root project and set of requested tasks; rerunning the same tasks replaces that invocation's previous result. The full build history remains available on Tuist.

Comments are enabled by default, preserving reporting for existing integrations. To turn them off or back on for a project, open **Project Settings → Integrations** and toggle **GitHub → Run report comments**. Each project has its own setting; repository connections remain managed in organization settings.

Disabling comments does not disable build or test uploads, GitHub Actions job summaries, repository connections, or other GitHub integration features. Existing comments are not deleted.

![An image that shows the pull request comment](/images/guides/integrations/gitforge/github/pull-request-comment.png)

> [!NOTE]
> **Requirements**
>
> The comment is only posted when your CI runs are <.localized_link href="/guides/server/authentication#continuous-integration">authenticated</.localized_link>.

> [!NOTE]
> **`GITHUB_REF`**
>
> If you have a custom workflow that's not triggered on a PR commit, but for example, a GitHub comment, you might need to ensure that the `GITHUB_REF` variable is set to either `refs/pull/<PR_NUMBER>/merge` or `refs/pull/<PR_NUMBER>/head`.
>
> You can run the relevant command, like `tuist share`, with the prefixed `GITHUB_REF` environment variable: <code v-pre>GITHUB_REF="refs/pull/${{ github.event.issue.number }}/head" tuist share</code>

## Pull request artifacts {#pull-request-artifacts}

On GitHub.com, Tuist also publishes the run report as a [pull request artifact](https://docs.github.com/en/pull-requests/reference/pull-request-artifacts). It opens in the pull request's **Artifacts** tab and starts with what needs your attention:

- **Test failures**, with the error and how often each test passed in other CI runs of the last 30 days.
- **Flaky tests** that failed and passed on the same commit, and when they last flaked.
- **Changed lines without a test**, shown in the code.

Previews, test runs, builds, and coverage by module and file follow.

![The Tuist run report as a pull request artifact, with a summary of tests, coverage, and builds, and a flaky test](/images/guides/integrations/gitforge/github/pull-request-artifact.png)

Pull request artifacts are in public preview, so each person who wants to see the report turns them on for their own GitHub account:

1. On GitHub, click your profile picture, then **Feature preview**.
2. Select **Pull Request Artifacts**, then click **Enable**.

The pull request comment stays available for everyone else, and for GitHub Enterprise Server. Turning off **Run report comments** in **Project Settings → Integrations** turns off both.

## GitHub Actions job summary {#github-actions-job-summary}

The Tuist CLI and Gradle plugin write test and build results to the [job summary](https://github.blog/news-insights/product-news/supercharging-github-actions-with-job-summaries/) in GitHub Actions. The summary links to the full report on Tuist, where richer insights such as flaky tests and bundle-size deltas are available.

For Gradle, each successfully uploaded build or test report appends its own summary, preserving other content written by tools such as `gradle/actions/setup-gradle`. This requires a plugin version that includes job summary support; older Gradle plugin versions only report through the GitHub App's PR comment. The GitHub App does not need to be connected for job summaries, and disabling **Run report comments** does not affect them.

When a GitHub Actions summary destination is available, Gradle waits for uploads and summaries before exiting, even if `uploadInBackground` is enabled. GitHub captures the summary when the workflow step finishes.

![An image that shows the Tuist run report in the GitHub Actions job summary](/images/guides/integrations/gitforge/github/github-actions-job-summary.png)

This is particularly useful with [merge queues](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/configuring-pull-request-merges/managing-a-merge-queue). A merge queue run is not attached to a pull request, so no comment is posted, but the job summary still surfaces the results.

> [!NOTE]
> **Requirements**
>
> Job summaries require a successful report upload. On the hosted Tuist server, your CI runs must be <.localized_link href="/guides/server/authentication#continuous-integration">authenticated</.localized_link>. Self-hosted instances can also accept credential-free reports when network-trusted report publishing is enabled.
