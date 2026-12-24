---
{
  "title": "SCIM provisioning",
  "titleTemplate": ":title | Authentication | Integrations | Guides | Tuist",
  "description": "Learn how to configure SCIM provisioning with Okta or Microsoft Entra ID."
}
---
# SCIM provisioning {#scim-provisioning}

Tuist supports SCIM 2.0 provisioning so an identity provider can create, update, and deprovision organization members automatically.

SCIM is configured from the **Authentication** tab in your organization settings. The SCIM token is an organization-owned account token scoped to SCIM access and is shown only once when generated.

> [!NOTE]
> SCIM controls membership and lifecycle. It does not replace <.localized_link href="/guides/integrations/authentication/sso">Single Sign-On</.localized_link>. Configure SSO separately if provisioned users should also sign in through your identity provider.

Provisioned users are already organization members. When they sign in with the same email address, that membership can establish trust for linking their provider identity. The <.localized_link href="/guides/integrations/authentication/sso#verify-a-login-email-domain">verified login email domain</.localized_link> and <.localized_link href="/guides/integrations/authentication/sso#choose-an-enrollment-policy">enrollment policy</.localized_link> control users who have not already been provisioned or added to the organization.

## Okta {#okta}

Okta uses two separate applications for Tuist:

- An **OIDC Web Application** for signing in to Tuist.
- A **SCIM 2.0 Test App (Header Auth)** application for provisioning users and groups into Tuist.

Configure <.localized_link href="/guides/integrations/authentication/sso#okta">Okta SSO</.localized_link> first if users should sign in with Okta, then configure SCIM provisioning with the steps below.

### Step 1: Generate a Tuist SCIM token {#okta-step-1}

1. In Tuist, navigate to your organization's **Authentication** settings tab.
2. In the **SCIM provisioning** section, copy the **SCIM endpoint URL**. It should end in `/scim/v2`.
3. Click **Generate token**.
4. Name the token (for example, `Okta`).
5. Copy the generated token. Tuist shows the token only once.

### Step 2: Add the Okta SCIM app {#okta-step-2}

1. In your Okta admin dashboard, go to **Applications > Applications > Browse App Catalog**.
2. Search for and add **SCIM 2.0 Test App (Header Auth)**.
3. Name it something recognizable, such as `Tuist SCIM`.
4. Complete the sign-on settings for the SCIM test app. Tuist does not use this app for sign-in; sign-in is handled by the OIDC application from the SSO guide.

### Step 3: Configure the API integration {#okta-step-3}

1. Open the SCIM app's **Provisioning** tab.
2. Under **Settings > Integration**, click **Configure API Integration** or **Edit**.
3. Check **Enable API integration**.
4. Paste the Tuist **SCIM endpoint URL** into Okta's **Base URL** field.
5. Paste the Tuist SCIM token into **API Token** prefixed with `Bearer `. For example, `Bearer tuist_scim_...`. Okta sends this field as the `Authorization` header, and Tuist expects a bearer token.
6. Enable **Import Groups** if you want Okta to read Tuist's SCIM groups.
7. Click **Test API Credentials**. Okta should report that the integration was verified successfully.
8. Click **Save**.

### Step 4: Enable provisioning actions {#okta-step-4}

1. In the SCIM app's **Provisioning** tab, open **Settings > To App**.
2. Click **Edit**.
3. Enable:
   - **Create Users**
   - **Update User Attributes**
   - **Deactivate Users**
4. Click **Save**.

### Step 5: Assign users or groups {#okta-step-5}

1. Open the SCIM app's **Assignments** tab.
2. Assign the users or groups that should be provisioned into Tuist.
3. Assign the same users or groups to the Okta OIDC application if they should also be able to sign in with SSO.
4. Check Tuist's **Members** tab to verify that assigned users appear in the organization.

To test deprovisioning, unassign or deactivate a user in Okta and verify that they disappear from the Tuist organization's **Members** tab.

### Assigning roles {#okta-assigning-roles}

Tuist has three <.localized_link href="/guides/server/accounts-and-projects#roles">roles</.localized_link>: `admin`, `user`, and `viewer`. Tuist exposes one SCIM group per role: `Tuist Admins`, `Tuist Users`, and `Tuist Viewers`. Map Okta groups to them with **Group Push**:

1. Pick or create an Okta group for each role you want to assign, and assign those groups on the SCIM app's **Assignments** tab.
2. Make sure **Import Groups** is enabled in the API integration, then open the SCIM app's **Import** tab and click **Import Now** so that Okta knows about Tuist's groups.
3. Open the SCIM app's **Push Groups** tab and click **Push Groups > Find groups by name**.
4. Select an Okta group, choose **Link Group** as the push action, and pick the matching Tuist group. Tuist doesn't support creating groups through SCIM, so link to an existing group instead of creating a new one.
5. Click **Save** and repeat for the remaining roles.

Adding a user to a linked group gives them that role. Removing them from the group moves them back to the role the organization enrolls single sign-on members at, which is `user` unless an administrator changed it under **Settings > Authentication**. Users who aren't in any linked group get that role too. Removing a user from a group doesn't remove them from the organization; unassign or deactivate them in Okta to do that.

## Microsoft Entra ID {#microsoft-entra-id}

Entra ID provisions Tuist through a non-gallery enterprise application. Configure <.localized_link href="/guides/integrations/authentication/sso#microsoft-entra-id">Microsoft Entra ID SSO</.localized_link> first if users should also sign in with Entra ID.

The application you register for single sign-on and the enterprise application you use for provisioning can be the same one. Provisioning is configured on the enterprise application entry.

### Step 1: Generate a Tuist SCIM token {#entra-step-1}

1. In Tuist, navigate to your organization's **Authentication** settings tab.
2. In the **SCIM provisioning** section, copy the **SCIM endpoint URL**. It should end in `/scim/v2`.
3. Click **Generate token**.
4. Name the token (for example, `Entra ID`).
5. Copy the generated token. Tuist shows the token only once.

### Step 2: Configure provisioning {#entra-step-2}

1. In the Microsoft Entra admin center, go to **Identity > Applications > Enterprise applications** and open the Tuist application.
2. Open **Provisioning** and set **Provisioning Mode** to **Automatic**.
3. Set **Tenant URL** to the Tuist SCIM endpoint URL.
4. Set **Secret Token** to the Tuist SCIM token. Enter the token on its own, without a `Bearer ` prefix; Entra ID adds the scheme itself.
5. Click **Test Connection**. Entra ID should report that the supplied credentials are authorized.
6. Save the configuration.

### Step 3: Set the matching attribute {#entra-step-3}

1. Under **Mappings**, open **Provision Microsoft Entra ID Users**.
2. Confirm that `userPrincipalName` or `mail` maps to the SCIM `userName` attribute, and that this attribute is the one used for **Matching precedence 1**.
3. Remove `externalId` from the matching attributes if it is present.

Tuist matches provisioned users by `userName`. It does not store the directory object identifier that Entra ID sends as `externalId`, so a filter on that attribute does not find an existing member and provisioning cycles can behave unpredictably.

### Step 4: Disable group provisioning {#entra-step-4}

Under **Mappings**, set **Provision Microsoft Entra ID Groups** to disabled.

Tuist's SCIM groups are a fixed group per organization role rather than directory groups you can create, so an attempt to provision a directory group fails. Assign roles as described below instead.

### Step 5: Assign users and start provisioning {#entra-step-5}

1. Open the application's **Users and groups** tab and assign the users or groups that should be provisioned into Tuist.
2. Return to **Provisioning** and start it.
3. Check Tuist's **Members** tab to verify that assigned users appear in the organization.

Entra ID provisions on its own schedule, which is typically every 40 minutes, so members do not appear instantly. Use **Provision on demand** to test a single user immediately.

To test deprovisioning, unassign or disable a user in Entra ID and verify that they disappear from the Tuist organization's **Members** tab.

If you later change the provisioning scope, for example from **Sync all users and groups** to **Sync only assigned users and groups**, click **Restart provisioning** afterwards. Entra ID applies the new scope, including deprovisioning users who are no longer in it, only after a restart.

### Assigning roles {#entra-assigning-administrators}

Tuist has three <.localized_link href="/guides/server/accounts-and-projects#roles">roles</.localized_link>: `admin`, `user`, and `viewer`. To set them from Entra ID:

1. In **App registrations**, open the Tuist application and add an app role for each Tuist role you want to assign. Set **Allowed member types** to **Users/Groups** and **Value** to `admin`, `user`, or `viewer`.
2. On the enterprise application's **Users and groups** tab, assign each user or group one of those app roles. A user can hold several app roles. Tuist applies the most privileged one, where `admin` outranks `user` and `user` outranks `viewer`, so a user who belongs to groups mapped to different roles gets the highest of them.
3. Under **Provisioning > Mappings**, open the **Advanced Options** dropdown and select **Edit target User attributes**. Add an attribute named `roles` with **Type** set to `String` and **Multi-Value** checked.
4. Under **Provisioning > Mappings > Provision Microsoft Entra ID Users**, click **Add New Mapping**. Set **Mapping type** to **Expression**, **Expression** to `AssertiveAppRoleAssignmentsComplex([appRoleAssignments])`, and **Target attribute** to the `roles` attribute you added.
5. Keep the provisioning scope set to **Sync only assigned users and groups**. `AssertiveAppRoleAssignmentsComplex` isn't compatible with **Sync all users and groups**.

`AssertiveAppRoleAssignmentsComplex` sends every app role a user holds, and it also sends removals, so taking a role away in Entra ID downgrades the user to the most privileged role they still hold. `SingleAppRoleAssignment([appRoleAssignments])` mapped to `roles[primary eq "True"].value` also works, but it only ever sends one role, and Entra ID gives no guarantee which one it picks when a user holds several.

Changing a user's app roles in Entra ID updates their Tuist role on the next provisioning cycle. A user provisioned without an app role, or with values other than `admin`, `user`, or `viewer`, gets the role the organization enrolls single sign-on members at, which is `user` unless an administrator changed it under **Settings > Authentication**.

## Lifecycle behavior {#lifecycle-behavior}

When your identity provider assigns a user to the provisioning application, Tuist creates the user if the email is not already known to Tuist, then adds them to the organization. If the email already belongs to an existing Tuist user outside the organization, Tuist adds that user and emails them about it only when the organization can show the user belongs to it: the email is in the organization's <.localized_link href="/guides/integrations/authentication/sso#verify-a-login-email-domain">verified login email domain</.localized_link> (on self-hosted instances, the saved login email domain of an Okta or custom provider), or the user has signed in through the organization's single sign-on. A user your SCIM integration created and that your organization still manages on its own, as described below, is added back too. Otherwise Tuist rejects the request with `409`, so that an identity provider can't pull someone into an organization, and under its single sign-on requirement, just by knowing their email. Invite those users from the organization's members page instead; once they accept, your identity provider manages them like any other member, and needs a new invitation to add them back after removing them. To roll out provisioning to people who already have Tuist accounts, verify the login email domain before assigning them, so the first provisioning cycle doesn't fail for each of them. Tuist also rejects with `409` an account another organization's SCIM integration created, so that an identity provider can't claim an account another organization manages.

Your identity provider can change a user's email (`userName`) only when both the current and the new email are in your <.localized_link href="/guides/integrations/authentication/sso#verify-a-login-email-domain">verified login email domain</.localized_link>, whichever single sign-on provider you use, so verify it before your identity provider changes emails. On self-hosted instances, the saved login email domain of an Okta or custom provider counts as verified. Verifying a domain requires single sign-on to be configured, so an organization that uses SCIM alone can't change emails. An organization can verify one domain, so your identity provider can't move users to another domain, or change emails in a Workspace's other domains.

Your organization must also still manage the account on its own. That means Tuist created the account through your SCIM integration, and since then the user hasn't set a password, signed in with a provider other than your organization's single sign-on, claimed an agent registration, or joined another organization. A user who signed in and whose single sign-on link was then removed, for example by removing them from the members page, counts as managed again only when their email is in your verified login email domain and, with Google, once they sign in again. Once a user has claimed the account by signing in another way, it stays theirs even if that sign-in is later unlinked. Tuist rejects a change that doesn't meet these conditions with `400` and the `mutability` SCIM error type. It rejects it the same way while the user has an authenticator app enrolled, so that a new email can't be used to get past the app: the user turns the app off, your identity provider sends the change, and the user sets the app up again. Tuist still applies a deactivation sent in the same request, but no role change. Tuist also refuses to create users in, or rename users into, a login domain that another organization verified, and, on tuist.dev, Tuist's own domain. A rename clears the record that the user proved control of the old address.

When the owner of an address outside your verified login email domain claims an account your SCIM integration created, by resetting its password, signing in with a provider other than your organization's single sign-on, or proving the address to connect an agent, their membership in your organization ends, because they never agreed to it. It stays if they are the organization's only member. Your identity provider then gets `404` for that user and `409` if it tries to create them again. Invite them from the members page to add them back, or verify the login email domain before provisioning so that claiming an account doesn't affect membership. On self-hosted instances, the saved login email domain of an Okta or custom provider counts as verified.

When your identity provider unassigns or deactivates the user, Tuist removes their organization role while preserving the user record and any work they own. Automatic enrollment doesn't add a deprovisioned user back, even if your organization turns it on later; only your identity provider provisioning them again, an invitation, or an administrator adding them does. When your organization enrolls single sign-on users automatically, Tuist also unlinks your single sign-on from their account, as removing a member from the members page does, so that automatic enrollment doesn't keep them in the organization. Until they sign in through your single sign-on again, your identity provider can add them back only if their email is in your verified login email domain, your organization still manages the account on its own, as described above, or, for a user your SCIM integration created, their email is in your Google Workspace domain and they haven't claimed the account another way. Deprovisioning does not disable the user globally, because the same Tuist user can belong to other organizations.

Tuist exposes three synthetic SCIM groups: `Tuist Admins`, `Tuist Users`, and `Tuist Viewers`. Adding a member to a group sets their organization role. Removing a member from the group that matches their current role moves them back to the enrollment role, and membership itself only ends when the user is unassigned or deactivated. Identity providers can also set the role through the SCIM `roles` attribute on a user, with a value of `admin`, `user`, or `viewer`. An identity provider that sends several values gets the most privileged of them, where `admin` outranks `user` and `user` outranks `viewer`.

## Supported SCIM features {#supported-scim-features}

Tuist supports the SCIM 2.0 endpoints identity providers need for lifecycle management:

- `POST`, `GET`, `PUT`, `PATCH`, and `DELETE` for `/Users`.
- `GET` and `PATCH` for `/Groups`.
- SCIM discovery endpoints for `/ServiceProviderConfig`, `/ResourceTypes`, and `/Schemas`.
