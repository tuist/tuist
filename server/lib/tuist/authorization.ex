defmodule Tuist.Authorization do
  @moduledoc ~S"""
  A module to deal with authorization in the system.
  """
  use LetMe.Policy, error_reason: :forbidden

  object :run do
    action :create do
      desc("Allows members of a project to create runs.")
      allow([:authenticated_as_user, permits: "project:runs:write"])

      desc(
        "Allows the authenticated project to create the run if it matches the project for which the run is being created."
      )

      allow([:authenticated_as_project, :projects_match])

      desc("Allows an account token with project:runs:write scope to create runs.")
      allow([:authenticated_as_account, scopes_permit: "project:runs:write"])
    end

    action :read do
      desc("Allows the authenticated subject to read a project's run if the project is public.")
      allow(:public_project)

      desc("Allows members of a project to read runs.")
      allow([:authenticated_as_user, permits: "project:runs:read"])

      desc("Allows the authenticated project to read the run if it matches the project whose run is being read.")

      allow([:authenticated_as_project, :projects_match])

      desc("Allows users with ops access to read any run.")
      allow([:authenticated_as_user, :ops_access])

      desc("Allows an account token with project:runs:read or project:runs:write scope to read runs.")
      allow([:authenticated_as_account, scopes_permit: "project:runs:read"])
      allow([:authenticated_as_account, scopes_permit: {"project:runs:write", "project:runs:read"}])
    end

    # The session archive holds the CLI's logs and HTTP traffic for the run, and archives
    # uploaded by CLIs before body redaction contain credentials. Unlike `:read`, it is
    # never granted by a project being public, by an operator grant, nor to those who can
    # only read: a credential in an archive would let them write.
    action :read_session do
      desc("Allows members of a project who can write to download run session archives.")
      allow([:authenticated_as_user, permits: "project:runs:read_session"])

      desc("Allows the authenticated project to download the session archives of its own runs.")
      allow([:authenticated_as_project, :projects_match])

      desc("Allows an account token with project:runs:write scope to download session archives.")
      allow([:authenticated_as_account, scopes_permit: {"project:runs:write", "project:runs:read_session"}])
    end

    action :update do
      desc("Allows members of a project to update runs.")
      allow([:authenticated_as_user, permits: "project:runs:write"])

      desc("Allows the authenticated project to update the run if it matches the project whose run is being read.")

      allow([:authenticated_as_project, :projects_match])

      desc("Allows an account token with project:runs:write scope to update runs.")
      allow([:authenticated_as_account, scopes_permit: "project:runs:write"])
    end
  end

  object :bundle do
    action :create do
      desc("Allows members of a project to create bundles.")
      allow([:authenticated_as_user, permits: "project:bundles:write"])

      desc(
        "Allows the authenticated project to create the bundle if it matches the project for which the bundle is being created."
      )

      allow([:authenticated_as_project, :projects_match])

      desc("Allows an account token with project:bundles:write scope to create bundles.")
      allow([:authenticated_as_account, scopes_permit: "project:bundles:write"])
    end

    action :read do
      desc("Allows the authenticated subject to read a project's bundle if the project is public.")

      allow(:public_project)

      desc("Allows members of a project to read bundles.")
      allow([:authenticated_as_user, permits: "project:bundles:read"])

      desc("Allows the authenticated project to read the bundle if it matches the project whose bundle is being read.")

      allow([:authenticated_as_project, :projects_match])

      desc("Allows users with ops access to read any bundle.")
      allow([:authenticated_as_user, :ops_access])

      desc("Allows an account token with project:bundles:read or project:bundles:write scope to read bundles.")
      allow([:authenticated_as_account, scopes_permit: "project:bundles:read"])
      allow([:authenticated_as_account, scopes_permit: {"project:bundles:write", "project:bundles:read"}])
    end

    action :delete do
      desc("Bundle deletion is dashboard-only and is not available to project or account tokens.")

      desc("Allows members of a project to delete bundles.")
      allow([:authenticated_as_user, permits: "project:bundles:delete"])

      desc("Allows users with ops write access to delete any bundle.")
      allow([:authenticated_as_user, :ops_write_access])
    end
  end

  object :account do
    action :cache_create do
      desc("Allows members of an account to create entries in the account cache.")
      allow([:authenticated_as_user, :cache_write_policy_permits_subject, permits: "account:cache:write"])

      desc(
        "Allows an account token with account:cache:write scope to create entries in its own account's cache, or, for a user-issued token, in an account its issuer can write to."
      )

      allow([
        :authenticated_as_account,
        :cache_write_policy_permits_subject,
        scopes_permit: "account:cache:write"
      ])
    end

    action :cache_clean do
      desc("Allows members of an account who can write to the account cache to clean it.")
      allow([:authenticated_as_user, :cache_write_policy_permits_subject, permits: "account:cache:write"])

      desc(
        "Allows an account token that names the account:cache:write scope to clean the account cache. The ci scope and tokens issued by an exchange don't qualify."
      )

      allow([:authenticated_as_account, :cache_write_policy_permits_subject, scopes_granted: "account:cache:write"])

      desc("Until 4 January 2027, allows any account token that can write to the account cache to clean it.")

      allow([
        :ci_may_still_clean,
        :authenticated_as_account,
        :cache_write_policy_permits_subject,
        scopes_permit: "account:cache:write"
      ])
    end

    action :cache_read do
      desc("Allows members of an account to read the account cache.")
      allow([:authenticated_as_user, permits: "account:cache:read"])

      desc("Allows an account token with account:cache:read or account:cache:write scope to read account cache.")
      allow([:authenticated_as_account, scopes_permit: "account:cache:read"])
      allow([:authenticated_as_account, scopes_permit: {"account:cache:write", "account:cache:read"}])
    end

    action :cache_endpoint_read do
      desc("Allows members of an account to discover the account's cache endpoints.")
      allow([:authenticated_as_user, permits: "account:cache:read"])

      desc("Allows an authenticated project to discover cache endpoints for its own account.")
      allow([:authenticated_as_project, :accounts_match])

      desc("Allows an account token with account cache access to discover its account's cache endpoints.")
      allow([:authenticated_as_account, scopes_permit: "account:cache:read"])
      allow([:authenticated_as_account, scopes_permit: {"account:cache:write", "account:cache:read"}])

      desc("Allows an account token with project cache access to discover its account's cache endpoints.")
      allow([:authenticated_as_account, :accounts_match, :project_cache_scope_permits_account])
    end

    action :update do
      desc("Allows members of an account to update the account's settings.")
      allow([:authenticated_as_user, permits: "account:organization:write"])

      desc("Allows users with ops write access to update any account's settings.")
      allow([:authenticated_as_user, :ops_write_access])
    end

    action :authentication_update do
      desc("Allows members of an account to manage single sign-on, SCIM and login domains.")

      allow([:authenticated_as_user, permits: "account:authentication:write"])

      desc("Allows users with ops write access to manage single sign-on, SCIM and login domains on any account.")
      allow([:authenticated_as_user, :ops_write_access])
    end

    action :workload_identities_update do
      desc("Allows members of an account to manage workload identity trust policies.")

      allow([:authenticated_as_user, permits: "account:workload_identities:write"])

      desc("Allows users with ops write access to manage workload identity trust policies on any account.")
      allow([:authenticated_as_user, :ops_write_access])
    end

    action :integrations_update do
      desc("Allows members of an account to manage the GitHub app, Origin, Entire and other integration installations.")

      allow([:authenticated_as_user, permits: "account:integrations:write"])

      desc(
        "Allows users with ops write access to manage the GitHub app, Origin, Entire and other integration installations on any account."
      )

      allow([:authenticated_as_user, :ops_write_access])
    end

    # Tuist sends the GitHub Enterprise App's signed tokens and new webhook
    # secrets to this endpoint, so whoever sets it can collect them. No
    # permission key grants this; the User role can hold integrations:write.
    action :github_enterprise_api_url_update do
      desc("Allows admins of an account to change where Tuist sends its GitHub Enterprise App's API requests.")
      allow([:authenticated_as_user, :administers])

      desc("Allows users with ops write access to change the GitHub Enterprise API URL of any account.")
      allow([:authenticated_as_user, :ops_write_access])
    end

    action :agent_integrations_update do
      desc(
        "Allows members of an account to manage Amp, Claude, Devin and Gemini connections, which give agents account-wide CI access."
      )

      allow([:authenticated_as_user, permits: "account:agent_integrations:write"])

      desc(
        "Allows users with ops write access to manage Amp, Claude, Devin and Gemini connections, which give agents account-wide CI access on any account."
      )

      allow([:authenticated_as_user, :ops_write_access])
    end

    action :webhooks_update do
      desc("Allows members of an account to manage webhook endpoints and their deliveries.")

      allow([:authenticated_as_user, permits: "account:webhooks:write"])

      desc("Allows users with ops write access to manage webhook endpoints and their deliveries on any account.")
      allow([:authenticated_as_user, :ops_write_access])
    end

    action :ai_update do
      desc("Allows members of an account to manage the organization AI configuration.")
      allow([:authenticated_as_user, permits: "account:ai:write"])

      desc("Allows users with ops write access to manage the organization AI configuration on any account.")
      allow([:authenticated_as_user, :ops_write_access])
    end

    action :cache_settings_update do
      desc("Allows members of an account to manage the cache write policy and custom cache endpoints.")

      allow([:authenticated_as_user, permits: "account:cache_settings:write"])

      desc(
        "Allows users with ops write access to manage the cache write policy and custom cache endpoints on any account."
      )

      allow([:authenticated_as_user, :ops_write_access])
    end

    action :sandbox_settings_update do
      desc("Allows members of an account to manage sandbox settings and prebuilds.")

      allow([:authenticated_as_user, permits: "account:sandbox_settings:write"])

      desc("Allows users with ops write access to manage sandbox settings and prebuilds on any account.")
      allow([:authenticated_as_user, :ops_write_access])
    end

    action :images_update do
      desc("Allows members of an account to manage the account's images.")
      allow([:authenticated_as_user, permits: "account:images:write"])

      desc("Allows users with ops write access to manage any account's images.")
      allow([:authenticated_as_user, :ops_write_access])
    end

    # Luft runs commands in its workspaces and reads and publishes to the
    # account's connected repositories.
    action :luft_update do
      desc("Allows members of an account to start Luft threads and use their workspaces and repositories.")
      allow([:authenticated_as_user, permits: "account:luft:write"])

      desc("Allows users with ops write access to use Luft on any account.")
      allow([:authenticated_as_user, :ops_write_access])
    end

    # Their guests hold other people's checkouts and credentials, so no
    # permission key grants this.
    action :sandbox_guests_access do
      desc("Allows admins of an account to reach inside every sandbox, including those that serve an integration.")
      allow([:authenticated_as_user, :administers])

      desc("Allows users with ops write access to reach inside every sandbox of any account.")
      allow([:authenticated_as_user, :ops_write_access])
    end

    action :delete do
      desc("Allows members of an account to delete the account.")
      allow([:authenticated_as_user, permits: "account:organization:delete"])

      desc("Allows users with ops write access to delete any account.")
      allow([:authenticated_as_user, :ops_write_access])
    end
  end

  object :account_token do
    action :create do
      desc("Allows members of an account to create account tokens.")
      allow([:authenticated_as_user, permits: "account:tokens:write"])
    end

    action :read do
      desc("Allows members of an account to read account tokens.")
      allow([:authenticated_as_user, permits: "account:tokens:read"])

      desc("Allows users with ops access to read any account tokens.")
      allow([:authenticated_as_user, :ops_access])
    end

    action :delete do
      desc("Allows members of an account to delete account tokens.")
      allow([:authenticated_as_user, permits: "account:tokens:write"])
    end
  end

  object :artifact do
    action :create do
      desc("Allows members of a project to publish artifacts.")
      allow([:authenticated_as_user, permits: "project:previews:write"])
      allow([:authenticated_as_project, :projects_match])
      allow([:authenticated_as_account, scopes_permit: "project:previews:write"])
    end

    action :read do
      desc("Allows members of a project to read artifacts.")
      allow([:authenticated_as_user, permits: "project:previews:read"])
      allow([:authenticated_as_user, :ops_access])
      allow([:authenticated_as_project, :projects_match])
      allow([:authenticated_as_account, scopes_permit: "project:previews:read"])
      allow([:authenticated_as_account, scopes_permit: {"project:previews:write", "project:previews:read"}])
    end
  end

  object :preview do
    action :create do
      desc("Allows members of a project to create previews.")
      allow([:authenticated_as_user, permits: "project:previews:write"])

      desc(
        "Allows the authenticated project to create the preview if it matches the project for which the preview is being created."
      )

      allow([:authenticated_as_project, :projects_match])

      desc("Allows an account token with project:previews:write scope to create previews.")
      allow([:authenticated_as_account, scopes_permit: "project:previews:write"])
    end

    action :read do
      desc("Allows the authenticated subject to read a project's preview if the project is public.")

      allow(:public_project)

      desc("Allows members of a project to read previews.")
      allow([:authenticated_as_user, permits: "project:previews:read"])

      desc("Allows the authenticated project to read the preview if it matches the project whose preview is being read.")

      allow([:authenticated_as_project, :projects_match])

      desc("Allows users with ops access to read any preview.")
      allow([:authenticated_as_user, :ops_access])

      desc("Allows an account token with project:previews:read or project:previews:write scope to read previews.")
      allow([:authenticated_as_account, scopes_permit: "project:previews:read"])
      allow([:authenticated_as_account, scopes_permit: {"project:previews:write", "project:previews:read"}])
    end

    action :delete do
      desc("Allows members of a project to delete previews.")
      allow([:authenticated_as_user, permits: "project:previews:delete"])

      desc(
        "Allows the authenticated project to delete the preview if it matches the project whose preview is being deleted."
      )

      allow([:authenticated_as_project, :projects_match])

      desc("Allows an account token with project:previews:write scope to delete previews.")
      allow([:authenticated_as_account, scopes_permit: {"project:previews:write", "project:previews:delete"}])
    end
  end

  # A remote build runs a working tree's uncommitted changes, so its preview
  # stays with those who can read the project's previews by membership, even
  # when the project is public. `Tuist.AppBuilds.authorize_preview_read/3`
  # picks this or `preview`.
  object :remote_build_preview do
    action :read do
      desc("Allows members of a project to read its remote builds' previews.")
      allow([:authenticated_as_user, permits: "project:previews:read"])

      desc("Allows the authenticated project to read its own remote builds' previews.")
      allow([:authenticated_as_project, :projects_match])

      desc("Allows users with ops access to read any remote build's preview.")
      allow([:authenticated_as_user, :ops_access])

      desc(
        "Allows an account token with project:previews:read or project:previews:write scope to read remote builds' previews."
      )

      allow([:authenticated_as_account, scopes_permit: "project:previews:read"])
      allow([:authenticated_as_account, scopes_permit: {"project:previews:write", "project:previews:read"}])
    end
  end

  # Who can subscribe to a notification event for a project (`Tuist.Notifications`).
  # Each event type names its action here. Checked when a rule is saved and again
  # for each recipient when the event fires, so leaving an organization stops its
  # notifications. Members only: public-project readers and ops grants can't subscribe.
  object :notification do
    action :preview_published do
      desc("Allows members of a project's account to be notified when one of its previews is published.")
      allow([:authenticated_as_user, permits: "project:notifications:subscribe"])
    end
  end

  object :project do
    action :cache_create do
      desc("Allows members of a project's account to create entries in the project cache.")
      allow([:authenticated_as_user, :cache_write_policy_permits_subject, permits: "project:cache:write"])

      desc(
        "Allows the authenticated project to create cache entries if it matches the project whose cache is being written."
      )

      allow([:authenticated_as_project, :projects_match])

      desc("Allows an account token with project:cache:write scope to create project cache entries.")
      allow([:authenticated_as_account, :cache_write_policy_permits_subject, scopes_permit: "project:cache:write"])
    end

    action :cache_read do
      desc("Allows the authenticated subject to read a project's cache if the project is public.")
      allow(:public_project)

      desc("Allows members of a project's account to read the project cache.")
      allow([:authenticated_as_user, permits: "project:cache:read"])

      desc("Allows the authenticated project to read the cache if it matches the project whose cache is being read.")

      allow([:authenticated_as_project, :projects_match])

      desc("Allows users with ops access to read any project cache.")
      allow([:authenticated_as_user, :ops_access])

      desc("Allows an account token with project:cache:read or project:cache:write scope to read project cache.")
      allow([:authenticated_as_account, scopes_permit: "project:cache:read"])
      allow([:authenticated_as_account, scopes_permit: {"project:cache:write", "project:cache:read"}])
    end

    # Cleaning deletes what every other build relies on, so it takes more than
    # the write access CI has: any workflow run gets a `ci` token, including one
    # for a pull request.
    action :cache_clean do
      desc("Allows members of a project's account who can write to the project cache to clean it.")
      allow([:authenticated_as_user, :cache_write_policy_permits_subject, permits: "project:cache:write"])

      desc("Allows the authenticated project to clean its own cache.")
      allow([:authenticated_as_project, :projects_match])

      desc(
        "Allows an account token that names the project:cache:write scope to clean the project cache. The ci scope and tokens issued by an exchange don't qualify."
      )

      allow([:authenticated_as_account, :cache_write_policy_permits_subject, scopes_granted: "project:cache:write"])

      desc("Until 4 January 2027, allows any account token that can write to the project cache to clean it.")

      allow([
        :ci_may_still_clean,
        :authenticated_as_account,
        :cache_write_policy_permits_subject,
        scopes_permit: "project:cache:write"
      ])
    end

    action :create do
      desc("Allows members of an account to create projects.")
      allow([:authenticated_as_user, permits: "account:projects:create"])

      desc(
        "Allows an account token with project:admin:write scope and access to all of the account's projects to create a project in its account."
      )

      allow([
        :authenticated_as_account,
        :covers_all_projects,
        scopes_permit: {"project:admin:write", "account:projects:create"}
      ])
    end

    action :read do
      desc("Allows members of an account to read its projects.")
      allow([:authenticated_as_user, permits: "project:admin:read"])

      desc("Allows users with ops access to read any projects.")
      allow([:authenticated_as_user, :ops_access])

      desc("Allows an account token with project:admin:read or project:admin:write scope to read projects.")
      allow([:authenticated_as_account, scopes_permit: "project:admin:read"])
      allow([:authenticated_as_account, scopes_permit: {"project:admin:write", "project:admin:read"}])
    end

    action :update do
      desc("Allows members of an account to update its projects.")
      allow([:authenticated_as_user, permits: "project:admin:write"])

      desc("Allows an account token with project:admin:write scope to update a project it can access.")

      allow([
        :authenticated_as_account,
        scopes_permit: "project:admin:write"
      ])
    end

    # Queuing a remote build hands the job a clone token for the project's
    # repository and a token that writes its Previews, builds and tests, and
    # runs an uploaded patch, so a token restricted to other projects may not.
    action :remote_build do
      desc("Allows members of a project's account to build the project on the account's runners.")
      allow([:authenticated_as_user, permits: "account:remote_builds:write"])

      desc("Allows users with ops write access to build any project on its account's runners.")
      allow([:authenticated_as_user, :ops_write_access])

      desc(
        "Allows an account token with account:runners:write scope to build a project it can access, when the user it was issued to, if any, administers the account."
      )

      allow([:authenticated_as_account, scopes_permit: {"account:runners:write", "account:remote_builds:write"}])

      desc(
        "Allows an account token with account:remote_builds:write scope to build a project it can access, when the user it was issued to, if any, administers the account."
      )

      allow([:authenticated_as_account, scopes_permit: "account:remote_builds:write"])
    end

    action :delete do
      desc("Allows members of an account to delete its projects.")
      allow([:authenticated_as_user, permits: "project:delete"])

      desc("Allows an account token with project:admin:write scope to delete a project it can access.")

      allow([
        :authenticated_as_account,
        scopes_permit: {"project:admin:write", "project:delete"}
      ])
    end
  end

  object :dashboard do
    action :read do
      desc("Allows anyone to read a public project dashboard.")
      allow(:public_project)

      desc("Allows members of an account to read its private project dashboards.")
      allow([:authenticated_as_user, permits: "project:dashboard:read"])

      desc("Allows users with ops access to read any dashboard.")
      allow([:authenticated_as_user, :ops_access])
    end
  end

  # Browser dashboards only. There is deliberately no `authenticated_as_project`
  # or `authenticated_as_account` rule here: the account handle in the URL is the
  # sole subject, and machine callers read the same data through the API objects,
  # which carry their own scoped rules. Granting a token this action would widen
  # the API surface without a caller, so add a scoped rule only alongside an API
  # endpoint that needs it.
  object :account_dashboard do
    action :read do
      desc("Allows anyone to read a public account's non-admin dashboards.")
      allow(:public_account)

      desc("Allows members of an account to read its dashboards.")
      allow([:authenticated_as_user, permits: "project:dashboard:read"])

      desc("Allows users with ops access to read any account dashboard.")
      allow([:authenticated_as_user, :ops_access])
    end
  end

  object :billing do
    action :read do
      desc("Allows admins to read billing information for Tuist hosted accounts.")
      allow([:authenticated_as_user, :billing_available, permits: "account:billing:read"])

      desc("Allows users with ops access to read any billing information.")
      allow([:authenticated_as_user, :ops_access])
    end

    action :update do
      desc("Allows admins to update billing information for Tuist hosted accounts.")
      allow([:authenticated_as_user, :billing_available, permits: "account:billing:write"])
    end

    action :usage_read do
      desc("Allows members of an account to read organization token usage.")
      allow([:authenticated_as_user, permits: "account:usage:read"])

      desc("Allows users with ops access to read any organization token usage.")
      allow([:authenticated_as_user, :ops_access])
    end
  end

  object :projects do
    action :read do
      desc("Allows members of an account to read its projects.")
      allow([:authenticated_as_user, permits: "project:admin:read"])

      desc("Allows users with ops access to read any projects.")
      allow([:authenticated_as_user, :ops_access])

      desc("Allows an account token of the account with project:admin:read scope to read its projects.")
      allow([:authenticated_as_account, scopes_permit: "project:admin:read"])
    end
  end

  object :runners do
    action :read do
      desc("Allows anyone to read runner state for a public account.")
      allow(:public_account)

      desc("Allows members of an account to read runner jobs, workflows, and live runner state.")
      allow([:authenticated_as_user, permits: "account:runners:read"])

      desc("Allows users with ops access to read runner jobs, workflows, and live runner state.")
      allow([:authenticated_as_user, :ops_access])

      desc("Allows an account token with account:runners:read or account:runners:write scope to read runner state.")
      allow([:authenticated_as_account, scopes_permit: "account:runners:read"])
      allow([:authenticated_as_account, scopes_permit: {"account:runners:write", "account:runners:read"}])

      desc(
        "Allows an account token with account:remote_builds:write scope to read runner state, so it can follow the builds it starts."
      )

      allow([:authenticated_as_account, scopes_permit: {"account:remote_builds:write", "account:runners:read"}])
    end

    # A remote build runs a working tree's uncommitted changes, so its job and
    # logs stay with the account's members even when the account is public,
    # as its Preview does.
    action :remote_build_read do
      desc("Allows members of an account to read its remote builds' jobs and logs.")
      allow([:authenticated_as_user, permits: "account:remote_builds:read"])

      desc("Allows users with ops access to read any remote build's job and logs.")
      allow([:authenticated_as_user, :ops_access])

      desc("Allows an account token with account:runners:read or account:runners:write scope to read remote builds.")
      allow([:authenticated_as_account, scopes_permit: {"account:runners:read", "account:remote_builds:read"}])
      allow([:authenticated_as_account, scopes_permit: {"account:runners:write", "account:remote_builds:read"}])

      desc("Allows an account token with account:remote_builds:write scope to read remote builds.")
      allow([:authenticated_as_account, scopes_permit: {"account:remote_builds:write", "account:remote_builds:read"}])
    end

    # What checks print stays with the account's members even when the account
    # is public. Its runs are read with :read.
    action :check_logs_read do
      desc("Allows members of an account to read its checks' logs.")
      allow([:authenticated_as_user, permits: "account:runners:read"])

      desc("Allows users with ops access to read any account's checks' logs.")
      allow([:authenticated_as_user, :ops_access])

      desc("Allows an account token with account:runners:read or account:runners:write scope to read checks' logs.")
      allow([:authenticated_as_account, :accounts_match, scopes_permit: "account:runners:read"])
      allow([:authenticated_as_account, :accounts_match, scopes_permit: "account:runners:write"])
    end

    # Starting and cancelling remote builds, without the rest of :update
    # (runner profiles, other API jobs, volumes, secrets). Agents get this
    # through account:remote_builds:write; the project's :remote_build check
    # still applies to every build.
    action :remote_build_write do
      desc("Allows members of an account to start and cancel its remote builds.")
      allow([:authenticated_as_user, permits: "account:remote_builds:write"])

      desc("Allows users with ops write access to start and cancel any account's remote builds.")
      allow([:authenticated_as_user, :ops_write_access])

      desc(
        "Allows an account token with account:runners:write or account:remote_builds:write scope to start and cancel the account's remote builds."
      )

      allow([:authenticated_as_account, scopes_permit: {"account:runners:write", "account:remote_builds:write"}])
      allow([:authenticated_as_account, scopes_permit: "account:remote_builds:write"])
    end

    action :update do
      desc(
        "Allows members of an account to manage its runner profiles, run and cancel API jobs, and clear its runner volumes."
      )

      allow([:authenticated_as_user, permits: "account:runners:write"])

      desc("Allows users with ops write access to manage any account's runner profiles and runner volumes.")
      allow([:authenticated_as_user, :ops_write_access])

      desc(
        "Allows an account token with account:runners:write scope to manage runner profiles, run and cancel API jobs, and clear runner volumes."
      )

      allow([:authenticated_as_account, scopes_permit: "account:runners:write"])
    end

    # Attaching a shell or a VNC session to a running VM executes commands on
    # it, so it is a separate permission from reading runner state and is
    # deliberately withheld from read-only viewers. It reaches whatever the job
    # was given, so a job that received the account's secrets also needs
    # :secrets_update (`Tuist.Runners.InteractiveSessions`).
    action :interactive_access do
      desc("Allows members of an account to attach an interactive shell or VNC session to its runners.")

      allow([:authenticated_as_user, permits: "account:runners:interactive"])
    end
  end

  # Operators get neither: the names say what an account's jobs deploy to, and a
  # connection hands the values to jobs. Tokens must name the scope, and nothing
  # exchanged for a job's or an agent's identity qualifies. Secrets belong to the
  # whole account, so neither does a token limited to some projects.
  object :secrets do
    action :read do
      desc(
        "Allows members of an account to see its vaults, their secrets' names and their log. No one can read a value back."
      )

      allow([:authenticated_as_user, permits: "account:secrets:read"])

      desc(
        "Allows an account token for all projects, granted account:secrets:read or account:secrets:write by name, to do the same."
      )

      allow([:authenticated_as_account, :covers_all_projects, scopes_granted: "account:secrets:read"])
      allow([:authenticated_as_account, :covers_all_projects, scopes_granted: "account:secrets:write"])
    end

    action :update do
      desc("Allows members of an account to change its secrets and what may use them.")
      allow([:authenticated_as_user, permits: "account:secrets:write"])

      desc(
        "Allows an account token for all projects, granted account:secrets:write by name, to do the same, except adding a secret or connecting a vault (Tuist.Secrets)."
      )

      allow([:authenticated_as_account, :covers_all_projects, scopes_granted: "account:secrets:write"])
    end
  end

  # Entries name people and what they changed across the account's settings, so
  # tokens reach them under the same terms as the account's secrets.
  object :audit_log do
    action :read do
      desc("Allows members of an account to see who changed its settings.")
      allow([:authenticated_as_user, permits: "account:audit_log:read"])

      desc("Allows an account token for all projects, granted account:audit_log:read by name, to do the same.")
      allow([:authenticated_as_account, :covers_all_projects, scopes_granted: "account:audit_log:read"])
    end
  end

  object :sandboxes do
    action :read do
      desc("Allows members of an account to see its sandboxes and their project snapshots.")
      allow([:authenticated_as_user, permits: "account:sandboxes:read"])

      desc("Allows users with ops access to see any account's sandboxes.")
      allow([:authenticated_as_user, :ops_access])
    end

    action :update do
      desc("Allows members of an account to pause, resume, archive and delete its sandboxes and project snapshots.")

      allow([:authenticated_as_user, permits: "account:sandboxes:manage"])

      desc("Allows users with ops write access to pause, resume and delete any account's sandboxes.")
      allow([:authenticated_as_user, :ops_write_access])
    end

    action :write do
      desc(
        "Allows members of an account to create, use and manage its sandboxes through the API and run commands in them, except in sandboxes that serve an integration, which only admins reach inside."
      )

      allow([:authenticated_as_user, permits: "account:sandboxes:write"])

      desc(
        "Allows an account token with account:sandboxes:write scope to do what a user of the account can: create, use and manage its sandboxes through the API and run commands in them, except in sandboxes that serve an integration."
      )

      allow([:authenticated_as_account, scopes_permit: "account:sandboxes:write"])
    end
  end

  # Pulse holds one organization's telemetry, so only that account's own
  # producers write to it; reading stays with `account_dashboard`. Roles have no
  # permission for writing, so a user-issued token only needs its member's role.
  object :pulse do
    action :write do
      desc("Allows an account token with account:pulse:write scope to send its producers' errors to Pulse.")
      allow([:authenticated_as_account, scopes_permit: {"account:pulse:write", "account:organization:read"}])
    end
  end

  object :organization do
    action :read do
      desc("Allows members of an account to read organization info.")
      allow([:authenticated_as_user, permits: "account:organization:read"])

      desc("Allows users with ops access to read any organization info.")
      allow([:authenticated_as_user, :ops_access])

      desc(
        "Allows an account token with account:members:read or account:members:write scope to read organization members."
      )

      allow([:authenticated_as_account, scopes_permit: {"account:members:read", "account:organization:read"}])
      allow([:authenticated_as_account, scopes_permit: {"account:members:write", "account:organization:read"}])
    end

    action :update do
      desc("Allows members of an account to update organization info.")
      allow([:authenticated_as_user, permits: "account:organization:write"])
    end

    action :delete do
      desc("Allows members of an account to delete the organization.")
      allow([:authenticated_as_user, permits: "account:organization:delete"])
    end
  end

  object :invitation do
    action :create do
      desc("Allows members of an account to create invitations.")
      allow([:authenticated_as_user, permits: "account:invitations:write"])

      desc("Allows an account token with account:members:write scope to create invitations.")
      allow([:authenticated_as_account, scopes_permit: {"account:members:write", "account:invitations:write"}])
    end

    action :read do
      desc("Allows members of an account to read invitations.")
      allow([:authenticated_as_user, permits: "account:invitations:read"])

      desc("Allows users with ops access to read any invitations.")
      allow([:authenticated_as_user, :ops_access])

      desc("Allows an account token with account:members:read or account:members:write scope to read invitations.")
      allow([:authenticated_as_account, scopes_permit: {"account:members:read", "account:invitations:read"}])
      allow([:authenticated_as_account, scopes_permit: {"account:members:write", "account:invitations:read"}])
    end

    action :delete do
      desc("Allows members of an account to delete invitations.")
      allow([:authenticated_as_user, permits: "account:invitations:write"])

      desc("Allows an account token with account:members:write scope to delete invitations.")
      allow([:authenticated_as_account, scopes_permit: {"account:members:write", "account:invitations:write"}])
    end
  end

  object :member do
    action :update do
      desc("Allows members of an account to update members.")
      allow([:authenticated_as_user, permits: "account:members:write"])

      desc("Allows an account token with account:members:write scope to update members.")
      allow([:authenticated_as_account, scopes_permit: "account:members:write"])
    end

    action :delete do
      desc("Allows members of an account to remove members.")
      allow([:authenticated_as_user, permits: "account:members:write"])

      desc("Allows an account token with account:members:write scope to delete members.")
      allow([:authenticated_as_account, scopes_permit: "account:members:write"])
    end
  end

  # Making someone an admin, demoting or removing one, and choosing what the User
  # role allows all decide who holds which permission. Only admins may, whatever
  # else a role grants.
  object :admin_role do
    action :assign do
      desc("Allows admins of an account to give someone the Admin role or take it away.")
      allow([:authenticated_as_user, :administers])

      desc(
        "Allows an account token with account:members:write scope to give someone the Admin role or take it away, when the user it was issued to, if any, administers the account."
      )

      allow([:authenticated_as_account, :issuer_administers, scopes_permit: "account:members:write"])
    end
  end

  object :user_permissions do
    action :update do
      desc("Allows admins of an account to choose what its User role allows.")
      allow([:authenticated_as_user, :administers])
    end
  end

  object :project_url do
    action :access do
      desc("Allows anyone to access public project URLs.")
      allow(:public_project)

      desc("Allows members of an account to access private project URLs.")
      allow([:authenticated_as_user, permits: "project:dashboard:read"])
    end
  end

  object :command_event do
    action :read do
      desc("Allows reading command events if the user can read the associated project or if the project is public.")

      allow(:command_event_project_access)

      desc("Allows users with ops access to read any command events.")
      allow([:authenticated_as_user, :ops_access])
    end
  end

  object :automation_alert do
    action :create do
      desc("Allows members of a project to create automation alerts.")
      allow([:authenticated_as_user, permits: "project:alerts:write"])
    end

    action :read do
      desc("Allows members of a project to read automation alerts.")
      allow([:authenticated_as_user, permits: "project:alerts:read"])

      desc("Allows users with ops access to read any automation alerts.")
      allow([:authenticated_as_user, :ops_access])
    end

    action :update do
      desc("Allows members of a project to update automation alerts.")
      allow([:authenticated_as_user, permits: "project:alerts:write"])
    end

    action :delete do
      desc("Allows members of a project to delete automation alerts.")
      allow([:authenticated_as_user, permits: "project:alerts:write"])
    end
  end

  object :test do
    action :create do
      desc("Allows members of a project to create tests.")
      allow([:authenticated_as_user, permits: "project:tests:write"])

      desc(
        "Allows the authenticated project to create the test if it matches the project for which the test is being created."
      )

      allow([:authenticated_as_project, :projects_match])

      desc("Allows an account token with project:tests:write scope to create tests.")
      allow([:authenticated_as_account, scopes_permit: "project:tests:write"])
    end

    action :read do
      desc("Allows the authenticated subject to read a project's tests if the project is public.")
      allow(:public_project)

      desc("Allows members of a project to read tests.")
      allow([:authenticated_as_user, permits: "project:tests:read"])

      desc("Allows the authenticated project to read tests if it matches the project.")
      allow([:authenticated_as_project, :projects_match])

      desc("Allows users with ops access to read any tests.")
      allow([:authenticated_as_user, :ops_access])

      desc("Allows an account token with project:tests:read or project:tests:write scope to read tests.")
      allow([:authenticated_as_account, scopes_permit: "project:tests:read"])
      allow([:authenticated_as_account, scopes_permit: {"project:tests:write", "project:tests:read"}])
    end

    action :update do
      desc("Allows members of a project to update test data.")
      allow([:authenticated_as_user, permits: "project:tests:write"])

      desc("Allows an account token with project:tests:write scope to update tests data.")
      allow([:authenticated_as_account, scopes_permit: "project:tests:write"])
    end

    # Muting, skipping or flagging a test case can take it out of every CI gate.
    action :quarantine do
      desc("Allows members of a project to quarantine its test cases.")
      allow([:authenticated_as_user, permits: "project:tests:write"])

      desc(
        "Allows an account token granted project:tests:write by name to quarantine test cases. The ci preset is not enough: any branch's workflow can hold it."
      )

      allow([:authenticated_as_account, scopes_granted: "project:tests:write"])

      desc(
        "Allows a token exchanged for a GitHub Actions run of the project's repository on its default branch to quarantine test cases."
      )

      allow([:authenticated_as_account, {:scopes_permit, "project:tests:write"}, :default_branch_run])
    end
  end

  object :build do
    action :create do
      desc("Allows members of a project to create builds.")
      allow([:authenticated_as_user, permits: "project:builds:write"])

      desc(
        "Allows the authenticated project to create the build if it matches the project for which the build is being created."
      )

      allow([:authenticated_as_project, :projects_match])

      desc("Allows an account token with project:builds:write scope to create builds.")
      allow([:authenticated_as_account, scopes_permit: "project:builds:write"])
    end

    action :read do
      desc("Allows the authenticated subject to read a project's builds if the project is public.")
      allow(:public_project)

      desc("Allows members of a project to read builds.")
      allow([:authenticated_as_user, permits: "project:builds:read"])

      desc("Allows the authenticated project to read builds if it matches the project.")
      allow([:authenticated_as_project, :projects_match])

      desc("Allows users with ops access to read any builds.")
      allow([:authenticated_as_user, :ops_access])

      desc("Allows an account token with project:builds:read or project:builds:write scope to read builds.")
      allow([:authenticated_as_account, scopes_permit: "project:builds:read"])
      allow([:authenticated_as_account, scopes_permit: {"project:builds:write", "project:builds:read"}])
    end
  end

  object :ops do
    action :read do
      desc("Allows Tuist operators to access the internal ops panel.")
      allow([:authenticated_as_user, :internal_ops_access])
    end
  end
end
