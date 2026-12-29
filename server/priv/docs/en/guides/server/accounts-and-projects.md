---
{
  "title": "Accounts and projects",
  "titleTemplate": ":title | Server | Guides | Tuist",
  "description": "Learn how to create and manage accounts and projects in Tuist."
}
---
# Accounts and projects {#accounts-and-projects}

Some Tuist features require a server which adds persistence of data and can interact with other services. To interact with the server, you need an account and a project that you connect to your local project.

## Accounts {#accounts}

To use the server, you'll need an account. Signing up creates one with your first organization, so you have a place for your projects right away. Its handle comes from the identity provider (e.g. GitHub) or the first part of your email address, and it's also your username.

Organizations own projects and let you invite other members to collaborate on them. They are identified by a *handle* that's used when constructing URLs. You can create more of them, for example one for your company, and delete the first one in its **Settings** when you no longer need it. Deleting it deletes its projects and keeps your sign-in and username, so you can't use that handle for another organization.

You can manage the organization through the subcommands under <.localized_link href="/cli/organization">`tuist organization`</.localized_link>. To create a new organization, run:
```bash
tuist organization create {account-handle}
```

### Organization membership {#organization-membership}

Users can become organization members through an invitation, automatic single sign-on enrollment, or <.localized_link href="/guides/integrations/authentication/scim">System for Cross-domain Identity Management provisioning</.localized_link>.

Authenticating with an organization's identity provider does not grant membership by itself. The organization's <.localized_link href="/guides/integrations/authentication/sso#choose-an-enrollment-policy">single sign-on enrollment policy</.localized_link> determines whether a user from its trusted domain needs an invitation or may join automatically.

Administrators can invite a member from the dashboard or with <.localized_link href="/cli/organization/invite">`tuist organization invite`</.localized_link>. Pass `--role admin` or `--role viewer` to give the invitee a role other than `user` when they accept. An invitation works only while whoever sent it may still invite people with that role. If their role changes, another administrator can resend it from **Members**. Removing a member deletes the invitations they sent.

### Roles {#roles}

Every organization member holds one of three roles:

| Role | What it grants |
| --- | --- |
| **Admin** | Everything a user can do, plus managing the organization: members and invitations, projects, billing, tokens, webhooks, and settings. |
| **User** | Reads and acts on the organization's work: running builds and tests, writing to the cache, creating and deleting previews, and changing a test case's state. |
| **Viewer** | Reads the organization's work and changes none of it. Dashboards, builds, test runs, flaky and quarantined tests, previews, bundles, and runner activity are all readable. Attaching an interactive shell or VNC session to a runner is not, because it runs commands on the machine. Neither is downloading the session archive of a run, because its logs can hold credentials. |

Pick a role when you invite someone, and change it later from **Members** in the dashboard. A role set this way is never overwritten by a later sign-in.

### Audit log {#audit-log}

**Settings > Audit log** lists who changed the account's vaults, webhooks, workload trust policies, images and Amp workspace connections, newest first. Filter it by event or by resource. Vault and secret changes never include a secret's value. The jobs that received a secret are in the vaults' own <.localized_link href="/guides/features/remote-builds#secrets">activity log</.localized_link>.

Administrators can read the audit log. To let users read it too, turn on **View audit log** in **Members > User permissions**.

You can also read it from the terminal:

```bash
tuist account audit-log {account-handle}
tuist account audit-log {account-handle} --resource-type vault_secret --action deleted
tuist account audit-log {account-handle} --json
```

To collect it from a script, for example to copy it into your own logging system, call `GET /api/accounts/{account_handle}/audit-log` with an <.localized_link href="/guides/server/authentication#account-tokens">account token</.localized_link> that has the `account:audit_log:read` scope and access to all projects. Pass the response's `next_cursor` as `after` to read the next page.

## Projects {#projects}

Your projects need to be integrated with your account through a remote project. Continuing with the comparison with GitHub, it's like having a local and a remote repository where you push your changes. You can use the <.localized_link href="/cli/project">`tuist project`</.localized_link> to create and manage projects.

Projects are identified by a full handle, which is the result of concatenating the organization handle and the project handle. For example, if you have an organization with the handle `tuist`, and a project with the handle `tuist`, the full handle would be `tuist/tuist`.

The binding between the local and the remote project is done through the configuration file. If you don't have any, create it at `Tuist.swift` and add the following content:

```swift
let tuist = Tuist(fullHandle: "{account-handle}/{project-handle}") // e.g. tuist/tuist
```

> [!WARNING]
> **Tuist project-only features**
>
> Note that some features like <.localized_link href="/guides/features/cache/module-cache">module caching</.localized_link> require a Tuist-managed project. If you are not using Tuist to manage your project, you won't be able to use those features.


Your project's URL is constructed by using the full handle. For example, Tuist's dashboard, which is public, is accessible at [tuist.dev/tuist/tuist](https://tuist.dev/tuist/tuist), where `tuist/tuist` is the project's full handle.
