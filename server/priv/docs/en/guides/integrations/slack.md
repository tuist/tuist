---
{
  "title": "Slack",
  "titleTemplate": ":title | Integrations | Guides | Tuist",
  "description": "Learn how to use the Tuist integration for Slack."
}
---
# Tuist integration for Slack {#slack}

Tuist's integration for Slack surfaces build, test, and bundle insights directly in your channels. It turns monitoring from something your team has to remember to do into something that just happens. For example, your team can receive daily summaries of build performance, cache hit rates, or bundle size trends, and instant alerts the moment a key metric regresses or a test becomes flaky.

This page describes what the integration does, how to install it on a per-channel basis, and how Tuist handles your data. For details on how Tuist collects, manages, and stores third-party data, see our [privacy policy](https://tuist.dev/privacy).

## How the integration works {#how-it-works}

Tuist sends notifications into Slack via Slack's [Incoming Webhooks](https://docs.slack.dev/messaging/sending-messages-using-incoming-webhooks). The integration only requests the `incoming-webhook` scope. Each notification destination (project report, alert rule, flaky test alert, automation action) corresponds to a single Slack channel that you pick at install time. Slack creates one webhook URL per channel and Tuist stores it to deliver messages.

Tuist never reads messages, member lists, or any other data from your workspace. The integration only writes notifications into the channels you have explicitly authorized.

## Setup {#setup}

### Project reports {#project-reports}

Project reports deliver a daily summary of your project's build, test, and cache metrics into a Slack channel of your choice.

1. Open your project's notification settings in the Tuist dashboard.
2. Click **Select Slack channel** and choose the workspace and channel you want Tuist to post into. Slack will ask you to authorize the `incoming-webhook` scope and pick a single channel.
3. Choose the days of the week and the time of day you want the daily report to arrive.

![An image that shows the notifications settings with Slack report configuration](/images/guides/integrations/slack/notifications-settings.png)

Once configured, Tuist sends automated daily reports to the selected channel:

<img src="/images/guides/integrations/slack/report.png" alt="An image that shows a Slack report message" style="max-width: 500px;" />

> [!NOTE] PRIVATE CHANNELS
> <!-- -->
> To post into a private channel, open the channel inside Slack first and add it to the list of channels visible to the integration during the authorization step.
> <!-- -->

### Alert rules {#alert-rules}

Use <.localized_link href="/guides/features/automations#create-a-rule">Automations</.localized_link> to send Slack alerts for slower builds or test runs, lower cache hit rates, or larger bundles. Under **What**, add **Send Slack notification** and authorize the destination channel. Add a separate Slack action under **Recovery** if you want a message when the metric returns to normal.

Scoping a cache hit rate alert to your default branch is useful when only that branch populates the cache. Pull request branches that touch a low-level module legitimately miss the cache, and including them would make the alert fire on expected regressions.

A cache hit rate alert only compares windows it can compare fairly. Both windows have to hold as many runs as the rolling window size, and a source of cache data that only appears in one of the two windows is left out of both. A branch that hasn't accumulated twice the rolling window size in runs yet, or a branch name that matches nothing, therefore never triggers the rule. If you scope a rule to a low-traffic branch, keep the rolling window small enough that the branch fills it.

When an alert triggers, you'll receive a message like this in your Slack channel:

<img src="/images/guides/integrations/slack/alert.png" alt="An image that shows a Slack alert message" style="max-width: 500px;" />

> [!NOTE] COOLDOWN PERIOD
> <!-- -->
> New regression automations trigger once and only trigger again after the metric recovers. Enable **Recovery** to send a separate message when that happens. Existing alert rules keep their 24-hour cooldown when they move to Automations. You can still edit rules in **Settings → Notifications** until they move.
> <!-- -->

### Flaky test alerts {#flaky-test-alerts}

Flaky test alerts trigger the moment Tuist detects a new flaky test, helping you catch test instability before it impacts your team.

In **Automations**, click **Add automation**. Under **When**, choose **Flaky runs** and set a threshold and window. Select projects under **Where**. Under **What**, add **Send Slack notification** and choose a channel. Add **Mark as flaky** if you also want to flag the test.

When a test becomes flaky and meets your threshold, you'll receive a notification with a direct link to investigate the test case:

<img src="/images/guides/integrations/slack/flaky-test-alert.png" alt="An image that shows a Slack flaky test alert message" style="max-width: 500px;" />

### Slow test alerts {#slow-test-alerts}

Slow test alerts notify you when an individual test case gets slower than a duration you set, so you don't have to check the Test Cases table for slow tests.

To create one, go to your account's **Automations**, click **Add automation**, and under **When** pick **Test duration**. You can configure:

- **Statistic**: Average, p50, p90, or p99 of the test case's run durations.
- **Comparison** and **Seconds**: For example, greater or equal to 10 seconds.
- **Window**: The calendar window the statistic is computed over, such as `30d`.
- **Actions**: A **Send Slack notification** action is added by default. You can also mute or skip the test.

Durations are computed the same way as in the Test Cases table, over CI and local runs on every branch. A test case needs at least five runs in the window before it's measured. Each test case triggers once when it crosses the threshold; with **Recovery** enabled, the automation re-arms (and runs its recovery actions) once the test is back under the threshold for the recovery window.

### Grouped messages {#grouped-messages}

For individual test cases, **Send Slack notification** posts one message per test as soon as it matches by default. When many tests match at once, for example several flaky tests from the same test run, set the action's **Delivery** to **Grouped** instead. Project events and regressions always send immediate notifications.

Tuist then waits 5 minutes after the automation's first match and sends one message to the channel with every test case the automation matched in that time. The message names the automation and the project, then lists the test cases by module, each with a link and what happened to it, such as detected as flaky, muted, or slower than the threshold. Test cases that recovered are listed under their module with the others. To get one message a day instead, set **Delivery** to **Daily**. Tuist then sends the same message at 09:00 in the time zone of the project's [Slack report](#project-reports) schedule, or in UTC when the project has none, with every test case the automation matched since the previous one. Grouped and daily actions keep their own timing: an automation that groups its triggers and sends recoveries daily to the same channel posts the triggered tests within 5 minutes and the recovered ones at 09:00. When you change an action's delivery, the test cases it was still holding go out with the new delivery instead of being dropped. Instead of the message template, a grouped or daily action has a **Test line template** for each test's line. It takes the same variables plus `{{event}}`, what happened to the test, and defaults to `*<{{test_case.url}}|{{test_case.name}}>*  has been {{event}}`, the test case's name as a bold link followed by what happened to it.

## Disconnecting the integration {#disconnect}

To stop a notification, remove the configured Slack channel from the report, alert rule, or automation action in your Tuist dashboard. To revoke Tuist's access entirely, remove the webhook integration from inside Slack via **Settings & administration → Manage apps**.
