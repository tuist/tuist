defmodule Tuist.Accounts.AuditTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  alias Tuist.Accounts
  alias Tuist.Accounts.Audit
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Environment
  alias Tuist.Projects
  alias Tuist.Secrets
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  @source "docker.io/library/ubuntu@sha256:#{String.duplicate("ab", 32)}"
  @builder "ghcr.io/tuist/tuist-sandbox-template@sha256:#{String.duplicate("b", 64)}"

  setup %{conn: conn} do
    user = AccountsFixtures.user_fixture(preload: [:account])

    %{
      user: user,
      account: user.account,
      conn: conn |> TuistWeb.Authentication.put_current_user(user) |> put_req_header("content-type", "application/json")
    }
  end

  defp events(account), do: account |> Audit.list() |> Enum.map(&{&1.resource_type, &1.action, &1.actor})

  test "role permission changes reach the account log once", %{user: user} do
    org = AccountsFixtures.organization_fixture(creator: user, preload: [:account])
    role = Enum.find(Accounts.organization_roles(org), &(&1.preset == :user))
    scopes = ~w(account:audit_log:read account:secrets:read account:secrets:write)
    attrs = %{permissions: role.permissions ++ scopes}
    for _ <- 1..2, do: assert({:ok, _} = Accounts.update_organization_role(role, attrs, actor: user, source: :dashboard))

    assert [%{resource_type: "organization_role", action: "updated"} = event] = Audit.list(org.account)
    assert event.actor == Audit.describe(user)
    assert Enum.sort(event.metadata["permissions_added"]) == scopes
  end

  test "token creation records the issuer and scopes without credentials", %{user: user, account: account} do
    scopes = ~w(account:audit_log:read account:secrets:write)

    {:ok, {token, value}} =
      Accounts.create_account_token(%{
        account: account,
        created_by_account: user.account,
        name: "rotation",
        scopes: scopes,
        all_projects: true
      })

    assert [%{resource_type: "account_token", action: "created"} = event] = Audit.list(account)
    assert event.actor == Audit.describe(user)
    assert event.resource_id == token.id
    assert event.metadata == %{"name" => "rotation", "scopes" => scopes, "all_projects" => true}
    refute inspect(event) =~ value
  end

  test "ordinary and privileged keys retain an unlinked issuer without exposing email", %{user: user} do
    org = AccountsFixtures.organization_fixture(creator: user, preload: [:account])
    creator = AccountsFixtures.unlink_user(user)
    stub(Environment, :identity_readers_ready?, fn -> false end)

    for {name, scope} <- [{"cache", "project:cache:read"}, {"secrets", "account:secrets:write"}] do
      {:ok, {token, secret}} =
        Accounts.create_account_token(%{account: org.account, created_by_user: creator, name: name, scopes: [scope]})

      assert token.created_by_user_id == user.id
      event = Enum.find(Audit.list(org.account), &(&1.resource_id == token.id))
      assert event.actor == Audit.describe(user)
      assert Audit.actor_name(event.actor, Audit.actor_names([event])) == "User ##{user.id}"
      refute inspect(event) =~ user.email
      refute inspect(event) =~ secret
    end
  end

  test "trust policy changes record the user who made them", %{user: user, account: account} do
    {:ok, policy} =
      Accounts.create_oidc_trust_policy(
        account,
        %{
          "name" => "Agents",
          "issuer" => "https://identity.anthropic.com/issuers/iss_abc",
          "grant_profile" => "wag",
          "claims" => %{"tenant" => "iss_abc"}
        },
        user
      )

    {:ok, _} = Accounts.delete_oidc_trust_policy(account, policy.id, user)

    actor = %{"type" => "user", "id" => user.id}

    assert Enum.sort(events(account)) ==
             Enum.sort([{"oidc_trust_policy", "created", actor}, {"oidc_trust_policy", "deleted", actor}])

    assert Enum.all?(Audit.list(account), &(&1.metadata["issuer"] == "https://identity.anthropic.com/issuers/iss_abc"))
  end

  test "a refused trust policy change records nothing", %{user: user, account: account} do
    assert {:error, _} =
             Accounts.create_oidc_trust_policy(
               account,
               %{"name" => "Agents", "issuer" => "https://identity.anthropic.com/agents", "grant_profile" => "wag"},
               user
             )

    assert Audit.list(account) == []
  end

  test "webhook endpoint changes over the API record the actor and URLs, never the signing secret", %{
    conn: conn,
    user: user,
    account: account
  } do
    created =
      conn
      |> post(~p"/api/accounts/#{account.name}/webhooks", %{
        name: "events",
        url: "https://ampcode.com/webhooks/example",
        event_types: ["automation.triggered"]
      })
      |> json_response(201)

    id = created["endpoint"]["id"]
    secret = created["signing_secret"]

    conn
    |> put(~p"/api/accounts/#{account.name}/webhooks/#{id}", %{url: "https://elsewhere.example/hook"})
    |> json_response(200)

    conn |> delete(~p"/api/accounts/#{account.name}/webhooks/#{id}") |> response(204)

    actor = %{"type" => "user", "id" => user.id}

    assert Enum.sort(events(account)) ==
             Enum.sort([
               {"webhook_endpoint", "created", actor},
               {"webhook_endpoint", "updated", actor},
               {"webhook_endpoint", "deleted", actor}
             ])

    update = Enum.find(Audit.list(account), &(&1.action == "updated"))
    assert update.metadata["before"]["url"] == "https://ampcode.com/webhooks/example"
    assert update.metadata["after"]["url"] == "https://elsewhere.example/hook"

    stored = account |> Audit.list() |> inspect(limit: :infinity)
    refute stored =~ secret
    refute stored =~ String.slice(secret, -4, 4) <> "\""
  end

  test "an account token's change names the token, and an agent's names the agent", %{account: account} do
    subject = %AuthenticatedAccount{
      account: account,
      scopes: ["account:webhooks:write"],
      token_id: AccountsFixtures.account_token_fixture(account: account).id,
      connection: {:oidc_trust_policy, 7},
      workload_issuer: "https://identity.anthropic.com/issuers/iss_abc",
      workload_subject: "agent/agent_011",
      oidc_trust_policy_id: 7
    }

    {:ok, endpoint, _secret} =
      Tuist.Webhooks.create_endpoint(
        account.id,
        %{"name" => "events", "url" => "https://ampcode.com/hook", "event_types" => ["automation.triggered"]},
        subject
      )

    assert [%{resource_id: resource_id, actor: actor}] = Audit.list(account)
    assert resource_id == endpoint.id
    assert actor["type"] == "account_token"
    assert actor["token_id"] == subject.token_id
    assert actor["workload_subject"] == "agent/agent_011"
    assert actor["oidc_trust_policy_id"] == 7
    assert actor["connection"] == %{"type" => "oidc_trust_policy", "id" => 7}
  end

  test "account image registration, build requests and deletion are recorded", %{
    conn: conn,
    user: user,
    account: account
  } do
    stub(Environment, :account_image_builder, fn -> @builder end)
    path = "/api/accounts/#{account.name}/images"

    image = conn |> post(path, %{name: "ubuntu", source: @source}) |> json_response(201)
    # Replaying a registration changes nothing and records nothing.
    conn |> post(path, %{name: "ubuntu", source: @source}) |> json_response(201)
    conn |> post("#{path}/#{image["id"]}/build") |> json_response(202)

    other = conn |> post(path, %{name: "other", source: @source}) |> json_response(201)
    conn |> delete("#{path}/#{other["id"]}") |> response(204)

    actor = %{"type" => "user", "id" => user.id}

    assert Enum.sort(events(account)) ==
             Enum.sort([
               {"account_image", "registered", actor},
               {"account_image", "registered", actor},
               {"account_image", "build_requested", actor},
               {"account_image", "deleted", actor}
             ])
  end

  test "vault changes record who made them and what they touched, never the value", %{user: user, account: account} do
    project = ProjectsFixtures.project_fixture(account_id: account.id, name: "app")
    actor = Secrets.actor(user, :dashboard)
    {:ok, vault} = Secrets.create_vault(account, "ios", actor)
    {:ok, vault} = Secrets.put_secret(vault, "NPM_TOKEN", "s3cret-value", actor)
    {:ok, vault} = Secrets.put_secret(vault, "NPM_TOKEN", "0ther-value", actor)
    {:ok, vault} = Secrets.connect(vault, "remote_builds", "app", actor)
    {:error, _refused} = Secrets.put_secret(vault, "PATH", "s3cret-value", actor)
    {:ok, _} = Projects.delete_project(project, actor)
    {:ok, vault} = Secrets.delete_secret(vault, "NPM_TOKEN", actor)
    {:ok, _vault} = Secrets.delete_vault(vault, actor)

    events = Enum.reverse(Audit.list(account))

    assert Enum.map(events, &{&1.resource_type, &1.action, &1.metadata["name"], &1.metadata["project"]}) == [
             {"vault", "created", "ios", nil},
             {"vault_secret", "created", "NPM_TOKEN", nil},
             {"vault_secret", "updated", "NPM_TOKEN", nil},
             {"vault", "connected", "ios", "app"},
             {"vault", "disconnected", "ios", "app"},
             {"vault_secret", "deleted", "NPM_TOKEN", nil},
             {"vault", "deleted", "ios", nil}
           ]

    assert Enum.all?(events, &(&1.actor == %{"type" => "user", "id" => user.id}))
    refute inspect(events) =~ "-value"
  end
end
