---
{
  "title": "Single Sign-On",
  "titleTemplate": ":title | Authentication | Integrations | Guides | Tuist",
  "description": "Learn how to configure single sign-on, verify a login email domain, and choose how users join your organization."
}
---
# Single Sign-On {#single-sign-on}

Tuist offers single sign-on as a login option to provide additional account security for your organization.

Single sign-on is configured from the **Authentication** tab in your organization settings. Google Workspace, Okta, Microsoft Entra ID, and custom [OAuth 2.0](https://oauth.net/2/) providers are supported.

Microsoft Entra ID is an OpenID Connect provider that Tuist configures for you from your directory identifier. Everything this guide describes for custom providers, including login email domain verification and enrollment, applies to it as well.

> [!NOTE]
> Single sign-on controls how members authenticate and whether authenticated users may join automatically. <.localized_link href="/guides/integrations/authentication/scim">System for Cross-domain Identity Management provisioning</.localized_link> controls whether an identity provider can create, update, and deprovision organization members. For Okta, most organizations configure both.

## How access works {#how-access-works}

Provider identity, login discovery, and organization enrollment are separate concerns:

- **Provider issuer:** The provider organization or authorization server that authenticated the user. Tuist combines the provider, issuer, and stable provider user identifier when looking up a linked identity. For Okta, the issuer is represented by the Okta domain. For Microsoft Entra ID, it is derived from the directory (tenant) identifier. For a custom provider, it is represented by the provider URL.
- **Login email domain:** The email domain that Tuist uses to discover an Okta or custom provider from the general login page. Once verified, it also establishes which email addresses may be trusted for new account linking and automatic enrollment.
- **Enrollment policy:** Determines whether a user from the trusted domain needs an invitation or may join automatically.
- **Provisioning:** Creates and manages organization membership independently of the login flow.

When an organization saves an issuer other than the one it currently has saved, including when it re-enables one it used before, Tuist removes the identities linked under that issuer unless their email is on the organization's trusted login email domain. The next time a member whose identity was removed signs in through the provider, Tuist asks them to sign in to their account and confirm the link, unless the organization's SCIM manages the account. Members who only ever signed in through single sign-on reset their password first.

The provider issuer and login email domain are often different. For example, a company may use `example.com` for employee email while its provider issuer is `https://login.vendor.example.net`. New Okta and custom-provider configurations store these values separately.

### Verify a login email domain {#verify-a-login-email-domain}

Okta and custom-provider configurations require a verified login email domain before they can create a new Tuist account or link an existing account by its email address. Members can still <.localized_link href="/guides/integrations/authentication/sso#link-an-existing-account">link their existing account</.localized_link> while the domain is unverified.

1. Enter the employee email domain, such as `example.com`, in **Login email domain**.
2. Save the single sign-on configuration.
3. Add the text record shown by Tuist to the domain's [Domain Name System](https://www.cloudflare.com/learning/dns/dns-records/dns-txt-record/) configuration.
4. Return to the Authentication settings and click **Verify domain**.

A verified login email domain can belong to only one Tuist organization. Changing the domain clears its verification and requires publishing the new text record. Automatic enrollment remains paused until the domain is verified.

Tuist re-checks the text record daily. A record that stops resolving does not clear the verification straight away: the domain keeps it for 14 days, and the Authentication settings show **Verification expiring** along with the record to publish again. Publishing the record and verifying clears the warning. A domain whose record is still missing after 14 days returns to unverified, and provider discovery, identity linking, and automatic enrollment stop until it is verified again. A lookup that fails for any other reason does not refresh the timer and does not clear the verification on its own. Domains verified before daily re-checks were introduced are not re-checked.

Google Workspace sign-in and enrollment do not require this separate Tuist verification step because Google supplies the verified Workspace domain as part of the authenticated identity. Verify the domain if you also use <.localized_link href="/guides/integrations/authentication/scim">SCIM provisioning</.localized_link>: your identity provider can change the email of a member who has signed in with Google only once their domain is verified.

### Choose an enrollment policy {#choose-an-enrollment-policy}

Tuist supports two enrollment policies:

- **Invitation only:** A user needs an organization invitation. For Okta and custom providers, the login email domain must still be verified before the provider can create a brand-new Tuist account. An invited user with an existing Tuist account accepts the invitation first, then links the provider identity as described in <.localized_link href="/guides/integrations/authentication/sso#link-an-existing-account">Link an existing Tuist account</.localized_link>.
- **Automatic:** A user whose authenticated email matches the trusted domain can create or link an account and join the organization without an invitation. Google configurations use the Workspace domain. Okta and custom providers require a verified login email domain.

Google configurations default to automatic enrollment. New Okta and custom-provider configurations default to invitation-only enrollment.

Removing a member unlinks the organization's provider identity from their Tuist account and keeps the account. With automatic enrollment, signing in through the provider again enrolls them again, so also remove them in your identity provider to end their access.

The **Enforce single sign-on** setting is independent of enrollment. Access to the organization's protected browser pages requires a session authenticated through its current provider and issuer (or verified Google Workspace). A historical linked identity or authentication through a different organization's provider is insufficient. Ordinary sign-in to Tuist and access to other accounts remain available; enforcement does not grant organization membership. Anonymous public dashboards and time-limited operator support grants retain their separate access rules. App preview pages apply enforcement to organization members only, so preview links shared outside the organization keep working for previews visitors could already open.

Enforcement applies wherever a member's session reaches the organization:

- **Dashboard**: the organization's pages, and the tools they offer to browser agents through <.localized_link href="/guides/features/agentic-coding/mcp#webmcp">WebMCP</.localized_link>, require a session signed in with the organization's provider.
- **Tuist CLI, the Tuist app, MCP clients, and the API reference**: signing them in creates a credential that acts for the member in every organization, so it requires a session signed in through the organization that enforces single sign-on. Tuist sends a member who signed in another way to the provider first, and refuses sign-in with an email and password or with Apple. Each time one of these clients renews its credential, Tuist checks again. A credential obtained through the organization's single sign-on keeps renewing, and so does one obtained another way by a member who has signed in through the organization's provider before. Any other credential, such as one a member obtained with a password before the organization enforced single sign-on, keeps renewing for four weeks from its first renewal under enforcement; after that the client asks the member to sign in again. Signing in through the provider in that time, on the dashboard or with `tuist auth login`, keeps it renewing.

A member of several organizations that enforce single sign-on can't sign in to the CLI, the app, or MCP clients, because one session signs in through one organization.

### Choose the role enrolled members get {#choose-the-enrollment-role}

Members who join automatically get the <.localized_link href="/guides/server/accounts-and-projects#roles">role</.localized_link> set under **Role for enrolled members**, which is `user` unless an administrator changes it. Setting it to `viewer` opens sign-in to everyone in the directory without giving everyone the ability to change things.

The setting cannot be set to `admin`, applies to members provisioned over <.localized_link href="/guides/integrations/authentication/scim">SCIM</.localized_link> without a role as well as to those signing in, and never overwrites a role an administrator set by hand.

### Link an existing Tuist account {#link-an-existing-account}

A linked provider identity signs in to the whole Tuist account, including every other organization the account belongs to. For Okta and custom providers, Tuist links an existing account automatically only when its email address is on the verified login email domain, or when the organization's SCIM provisioning created the account.

Members whose account does not qualify link the identity themselves:

1. Log in to Tuist with the account's usual sign-in method.
2. Open Tuist from the identity provider, such as its application tile, or open one of the organization's projects if it enforces single sign-on.
3. Confirm the organization and the identity provider account that Tuist shows, then click **Link account**.

A member who starts with single sign-on while signed out is asked to log in first, and Tuist returns to the confirmation afterwards. Linking does not depend on domain verification, so members can use single sign-on before the domain is verified.

### Existing organizations {#existing-organizations}

All Okta and custom-provider organizations use the verified-domain model. Temporary compatibility mode has been removed.

If your login email domain is unverified:

- Existing linked members can continue signing in, and existing SSO enforcement still applies to organization members.
- The login page discovers your provider through existing organization membership only.
- Automatic enrollment is paused, and the provider cannot create new Tuist accounts, even with an invitation.
- Unlinked members sign in to their existing Tuist account and confirm the link as described above. Accounts created by the organization's SCIM provisioning can still link on first SSO sign-in.
- New sign-ups are not required to use your provider solely because their email address uses your domain.

Existing enabled enrollment and enforcement settings remain saved and can be turned off. Administrators can edit the configuration while the domain is unverified; enabling either setting requires verification. Verification resumes automatic enrollment for matching email addresses when that setting is enabled. Google Workspace behavior is unchanged.

Your **Login email domain** may already be filled in from your organization's members. Confirm the value, publish the text record, and click **Verify domain**. Keep the record published for daily re-checks.

## Google Workspace {#google}

Google Workspace single sign-on authenticates users against a Workspace domain. Administrators can allow matching users to join automatically or require an invitation.

> [!NOTE]
> **Prerequisites**
>
> You need a Google Workspace organization with a verified domain. You must also be authenticated with Google using an email tied to the domain you are setting up.

### Setup {#google-setup}

1. Navigate to your organization's **Authentication** settings tab.
2. Enable single sign-on.
3. Select **Google** as the provider.
4. Enter your Google Workspace domain, such as `example.com`.
5. Optionally enter your **Login email domain** and <.localized_link href="/guides/integrations/authentication/sso#verify-a-login-email-domain">verify it</.localized_link>, which SCIM provisioning needs to change members' emails.
6. Choose **Automatic enrollment** or invitation-only enrollment. Automatic enrollment is enabled by default for Google.
7. Optionally enable **Enforce single sign-on** after testing the login flow.
8. Click **Save changes**.

## Okta {#okta}

Okta uses [OpenID Connect](https://openid.net/developers/how-connect-works/) to authenticate members. The Okta domain identifies the provider issuer; the separately verified login email domain controls discovery, new account linking, and enrollment.

If you also want Okta to create, update, or deprovision members automatically, configure <.localized_link href="/guides/integrations/authentication/scim#okta">Okta System for Cross-domain Identity Management provisioning</.localized_link> after single sign-on is working.

### Step 1: Create an Okta application {#okta-step-1}

1. In your Okta admin dashboard, go to **Applications > Applications > Create App Integration**.
2. Select **OpenID Connect** and **Web Application**.
3. Set the application name, such as `Tuist`. Optionally upload the [Tuist logo](https://tuist.dev/images/tuist_dashboard.png).
4. Set the **Sign-in redirect URI** to the value shown on the Authentication settings page, such as `https://tuist.dev/users/auth/okta/callback`.
5. Under **Assignments**, choose the desired access control and save.
6. Copy the **Client ID** and **Client Secret** from the application's general settings. Note your **Okta domain**, such as `your-company.okta.com`.
7. Optionally, to allow login from the Okta dashboard, click **Edit** on General Settings, change **Login initiated by** to **Either Okta or App**, select **Display application icon to users**, and set the **Initiate login URI** to the value shown on the Authentication settings page.

### Step 2: Configure Tuist {#okta-step-2}

1. Navigate to your organization's **Authentication** settings tab.
2. Enable single sign-on.
3. Select **Okta** as the provider.
4. Enter the **Okta domain**, **Client ID**, and **Client Secret**.
5. Enter the employee email domain under **Login email domain**. For example, an Okta domain of `your-company.okta.com` may have a login email domain of `example.com`.
6. Click **Save changes**.
7. Add the text record shown by Tuist to the login email domain, then click **Verify domain**.
8. Choose whether users need an invitation or may enroll automatically, then save the configuration again.
9. Optionally enable **Enforce single sign-on** after testing the login flow.

### Step 3: Assign users to the Okta application {#okta-step-3}

Assign the users or groups that should be allowed to authenticate through the Okta application.

Assignment grants access to the login flow, but organization membership still follows the enrollment policy. If the same users are provisioned through System for Cross-domain Identity Management, Tuist links the Okta identity to the account SCIM created the first time the user signs in. A member whose account existed before SCIM added it is linked when their email address is on the verified login email domain, or after they confirm the link from their signed-in account.

## Microsoft Entra ID {#microsoft-entra-id}

Microsoft Entra ID authenticates members over [OpenID Connect](https://openid.net/developers/how-connect-works/). Tuist derives the authorization, token, and user information endpoints from your directory (tenant) identifier, so you only enter that value along with the application credentials.

If you also want Entra ID to create, update, or deprovision members automatically, configure <.localized_link href="/guides/integrations/authentication/scim#microsoft-entra-id">Microsoft Entra ID System for Cross-domain Identity Management provisioning</.localized_link> after single sign-on is working.

### Step 1: Register an Entra application {#entra-step-1}

1. In the [Microsoft Entra admin center](https://entra.microsoft.com), go to **Identity > Applications > App registrations > New registration**.
2. Set the application name, such as `Tuist`.
3. Under **Redirect URI**, select the **Web** platform and enter the value shown on the Authentication settings page, such as `https://tuist.dev/users/auth/oauth2/callback`.
4. Register the application, then copy the **Directory (tenant) ID** and the **Application (client) ID** from its overview page.
5. Go to **Certificates & secrets > New client secret**, create a secret, and copy its **Value**. Microsoft shows the value only once, and every client secret has an expiry date, so record when it needs to be rotated.
6. Go to **API permissions** and confirm that the delegated Microsoft Graph permissions `openid`, `profile`, and `email` are granted.
7. Optionally, to let members start the sign-in flow from the My Apps portal, set the **Home page URL** under **Branding & properties** to the value shown on the Authentication settings page.

### Step 2: Configure Tuist {#entra-step-2}

1. Navigate to your organization's **Authentication** settings tab.
2. Enable single sign-on.
3. Select **Microsoft Entra ID** as the provider.
4. Enter the **Directory (tenant) ID**, **Client ID**, and **Client Secret**.
5. Enter the employee email domain under **Login email domain**. For example, a directory whose users sign in as `first.last@example.com` has a login email domain of `example.com`.
6. Click **Save changes**.
7. Add the text record shown by Tuist to the login email domain, then click **Verify domain**.
8. Choose whether users need an invitation or may enroll automatically, then save the configuration again.
9. Optionally enable **Enforce single sign-on** after testing the login flow.

### Step 3: Assign users to the Entra application {#entra-step-3}

Assign the users or groups that should be allowed to authenticate. If the application is configured to require assignment, only assigned users can sign in.

Assignment grants access to the login flow, but organization membership still follows the enrollment policy. If the same users are provisioned through System for Cross-domain Identity Management, Tuist links the Entra identity to the account SCIM created the first time the user signs in. A member whose account existed before SCIM added it is linked when their email address is on the verified login email domain, or after they confirm the link from their signed-in account.

### Requirements for the email claim {#entra-email-claim}

Tuist reads the authenticated user's profile from the Microsoft Graph user information endpoint, which returns an email address only when the user has one available. A directory user whose `mail` attribute is empty cannot sign in, because Tuist has no address to match against the login email domain.

Confirm that the members you assign have an email address populated in the directory before rolling single sign-on out. Users synchronized from on-premises Active Directory without a mailbox are the most common case where this attribute is missing.

### Conditional Access and multifactor authentication {#entra-conditional-access}

Conditional Access policies, multifactor authentication, and sign-in risk policies apply to the Tuist application the same way they apply to any other Entra application, because they are evaluated during the authorization request. No additional Tuist configuration is required.

## Custom OAuth 2.0 provider {#custom-oauth-2-provider}

A custom OAuth 2.0 provider allows an organization to use an identity service other than Google Workspace or Okta. The provider's user information endpoint must return a stable user identifier and an email address.

1. In the provider, create an OAuth 2.0 web application.
2. Set the **Sign-in redirect URI** and optional **Initiate login URI** to the values shown in Tuist's Authentication settings.
3. In Tuist, enable single sign-on and select **OAuth2**.
4. Enter the provider URL, authorization endpoint, token endpoint, user information endpoint, client identifier, and client secret.
5. Enter and save the **Login email domain**. This is the employee email domain, not the provider URL.
6. Add the text record shown by Tuist to the login email domain, then click **Verify domain**.
7. Choose invitation-only or automatic enrollment and save the configuration.
8. Test sign-in before optionally enabling **Enforce single sign-on**.

The provider URL scopes identities to the issuing provider. The verified login email domain determines which email addresses Tuist may trust when linking or enrolling users.

## Command-line configuration {#command-line-configuration}

The command-line interface can configure Google Workspace or Okta and select an enrollment policy. For example:

```bash
tuist organization update sso example \
  --provider okta \
  --organization-id your-company.okta.com \
  --enrollment-policy invitation-only
```

Microsoft Entra ID and custom providers are configured from the organization's Authentication settings rather than the command line.

The `--organization-id` value identifies the provider organization. It is not the login email domain. Add and verify the login email domain from the organization's Authentication settings before enrolling new Okta users.

## Troubleshooting {#troubleshooting}

### Existing members can sign in, but new users cannot {#existing-members-can-sign-in-but-new-users-cannot}

For Okta and custom-provider configurations, confirm that the login email domain is verified. Then either invite the user or enable automatic enrollment.

### Single sign-on asks you to log in first {#single-sign-on-asks-you-to-log-in-first}

The email address of your Tuist account is not on the organization's verified login email domain, or the domain is not verified yet, so Tuist does not link the provider identity automatically. Log in with your usual sign-in method and confirm the link, as described in <.localized_link href="/guides/integrations/authentication/sso#link-an-existing-account">Link an existing Tuist account</.localized_link>.
### Tuist cannot find an organization for an email address {#tuist-cannot-find-an-organization-for-an-email-address}

Confirm that the user entered the expected employee email address and that its domain exactly matches the verified login email domain. Existing members may also be discovered through their current organization membership.

### Domain verification remains pending {#domain-verification-remains-pending}

Confirm that the text record name and value exactly match the values shown in Tuist. Domain Name System changes can take time to propagate, so retry verification after the record is publicly available.

### Sign-in stopped after changing the provider {#sign-in-stopped-after-changing-the-provider}

Confirm the new provider configuration, verify the login email domain, and test the login flow before enabling enforcement.

Saving an Okta or custom provider that wasn't active, including one you turned off earlier, unlinks it from members whose email isn't in your verified login email domain. Verify the domain before they sign in again, so that Tuist links them automatically.
