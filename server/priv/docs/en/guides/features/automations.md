---
{
  "title": "Automations",
  "titleTemplate": ":title · Features · Guides · Tuist",
  "description": "Create rules across your organization's projects to notify your team about failures, previews and regressions or quarantine flaky tests until they recover."
}
---
# Automations {#automations}

Open **Automations** in your organization's sidebar to manage rules across projects. A single rule can notify your team when either of two apps gets slower, without comparing one app's builds to the other's. Tuist evaluates each project separately, with its own baseline, recovery state and history.

## Create a rule {#create-a-rule}

For example, to notify your team when CI builds slow down:

1. Select **Add automation** and enter a name such as `Slow CI builds`.
2. Under **When**, choose **Build duration**. Set the metric to p90, the deviation to 20%, the rolling window to 100 builds and the environment to **CI**. Tuist compares the latest 100 qualifying builds with the previous 100.
3. Under **Where**, choose **Selected projects** and select one or more projects. Choose **All projects** instead if the rule should also cover every project you create later.
4. Under **What**, choose **Add action → Send Slack notification**, then **Select channel** and authorize the <.localized_link href="/guides/integrations/slack">Slack</.localized_link> channel. You can also choose **Send webhook** and select an account <.localized_link href="/guides/integrations/webhooks#automation-events">webhook endpoint</.localized_link> subscribed to `automation.triggered`.
5. To tell the team when builds return to normal, expand **Recovery**, enable it and add a recovery action. For a webhook, choose an endpoint subscribed to `automation.recovered`.
6. Select **Create**. Use **Filter → Project** to check which rules apply to each app.

To notify someone by email, choose **Add action → Send email** and select a member by their Tuist handle. Add another action for each additional recipient. Tuist sends a separate email for each match and checks membership again before delivery. You can also choose email under **Recovery** when the signal supports it.

## Choose a signal {#choose-a-signal}

The signal you select under **When** determines which conditions, actions and recovery options appear.

### Organization spend {#organization-spend}

Choose **Spend** to track all products or a single product across the organization. Select **Actual spend** for usage so far or **Projected spend** for an estimate at the end of the current billing cycle. Enter a threshold in USD and choose email, Slack or a webhook under **What**. To reach finance, choose **Send email → Billing contact**. Tuist uses the account's current billing address. You can skip project selection because the organization shares its usage allowances.

Tuist checks hourly and sends one notification per rule per billing cycle. Editing the threshold after a notification won't trigger another one that cycle. For the first 24 hours after renewal, Tuist also checks the previous cycle's actual spend for late usage reports.

For example, set projected runner spend to $500 for an early warning. Tuist waits for enough data to make a projection. The alert doesn't stop usage. Estimates use published rates after included allowances and before prepaid credits, so your invoice may differ.

### Project events {#project-events}

Choose **Build failed** or **Test run failed** to notify the team about each failure, or **Preview published** to tell testers a new build is ready. These events send emails, Slack notifications or webhooks immediately. They have no threshold or recovery action: a successful build is not a recovery notification for a failed build.

### Project regressions {#project-regressions}

Use a percentage deviation to send an email, Slack notification or webhook when a metric gets worse. For example:

- **Build duration** or **Test run duration**: watch for an increase in average, p50, p90 or p99 duration. Filter by scheme or environment to compare similar runs. **Test run duration** measures the whole run, not one test.
- **Cache hit rate**: watch for a drop on `main` to exclude expected misses on feature branches. Choose a window small enough that the branch has two full windows of builds to compare.
- **Bundle size**: choose a branch and compare install or download size with the previous bundle. Specify a bundle name to track one app.

A new rule triggers once per regression. It can trigger again only after Tuist measures a deviation below the threshold. Missing data doesn't count as recovery. Enabling **Recovery** adds a notification at that point; it isn't required to detect the next regression.

### Individual tests {#individual-tests}

Choose a comparison, threshold and window for a test metric. You can send an email, Slack notification or webhook, or change the test's state to **Muted**, **Skipped** or **Enabled**. Check your runner's quarantine support before relying on a state change to unblock CI.

- **Flaky runs** counts flaky runs; **Flakiness rate** measures their percentage. For example, mark a test as flaky and mute it after two flaky runs in seven days. Under **Recovery**, choose **No new flaky runs** for 14 days, then unmark the test and enable it again. Clearing the flaky flag alone doesn't release a muted test.
- **Test reliability** measures reliability on the default branch. Notify the team if it falls below 90%, then send a recovery message after a window with **No new failing runs**.
- **Test duration** measures one test's average, p50, p90 or p99 duration. Notify the owner when p90 exceeds 10 seconds and use **Condition clears** to wait until it stays below the limit for the recovery window. This signal doesn't offer flaky labels.

By default, tests already matching the condition receive no actions unless they recover and match again. For a **single project**, review the match count and select **Apply to existing matches** to run the actions once for those tests too, including notifications. The choice is recorded in the edit history and resets the next time you open the form.

To respond to a change rather than a metric, choose **Test updated** and select the events to watch. For example, send a webhook when someone marks a test as flaky. Like project events, these changes have no recovery window. To hear when the flag is removed, select **Unmarked as flaky** as an event.

## Find and edit existing rules {#existing-rules}

Existing project automations stay on their original project until you expand **Where**. Old project settings links open the filtered list, and old detail links still open that project's history. Search by name or filter by project, signal or action before creating a duplicate.

In the **Projects** column, select a project name or open **All projects** and choose a project. Review its current configuration and **Edit history** to see who changed the rule. When editing, expand the section you want to change and select **Save**. Filtering the list doesn't limit an edit: changing, disabling or deleting a shared rule affects all its projects.

Existing regression alerts keep their 24-hour cooldown when they move to **Automations**. Until a rule moves, edit it in the project's **Settings → Notifications**. Scheduled <.localized_link href="/guides/integrations/slack#project-reports">Slack reports</.localized_link> stay in project notification settings.
