defmodule Tuist.SecretsTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import Ecto.Query

  alias Tuist.Accounts
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Authorization
  alias Tuist.Authorization.TokenGrants
  alias Tuist.Checks.Run
  alias Tuist.Environment
  alias Tuist.Repo
  alias Tuist.Runners.RemoteBuilds.RemoteBuild
  alias Tuist.Secrets
  alias Tuist.Secrets.Secret
  alias Tuist.VCS
  alias Tuist.VCS.GitHubAppInstallation
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  setup do
    admin = AccountsFixtures.user_fixture(preload: [:account])
    %{account: account} = organization = AccountsFixtures.organization_fixture(creator: admin, preload: [:account])

    %{
      account: account,
      organization: organization,
      admin: admin,
      actor: Secrets.actor(admin, :dashboard),
      app: ProjectsFixtures.project_fixture(account_id: account.id, name: "app"),
      site: ProjectsFixtures.project_fixture(account_id: account.id, name: "site")
    }
  end

  # A vault with these secrets, whose values are "<name>-value", connected to these projects.
  defp vault(%{account: account, actor: actor}, name, secrets, projects) do
    {:ok, vault} = Secrets.create_vault(account, name, actor)
    for secret <- secrets, do: {:ok, _} = Secrets.put_secret(vault, secret, secret <> "-value", actor)
    for project <- projects, do: {:ok, _} = Secrets.connect(vault, "remote_builds", project, actor)
    {:ok, vault} = Secrets.get_vault(account, vault.id)
    vault
  end

  defp job(attrs \\ %{}) do
    Map.merge(
      %{workflow_job_id: System.unique_integer([:positive]), repository: "acme/app", commit_sha: "abc123"},
      attrs
    )
  end

  # A build of `project` that the admin started while signed in.
  defp build(context, project, attrs \\ %{}) do
    defaults = %{
      account_id: project.account_id,
      project_id: project.id,
      created_by_user_id: context.admin.id,
      receives_secrets: true
    }

    struct!(RemoteBuild, Map.merge(defaults, attrs))
  end

  defp received(build) do
    {:ok, values, withheld?} = Secrets.deliver(build, job())
    {values |> Map.keys() |> Enum.sort(), withheld?}
  end

  defp log(account, opts \\ []) do
    {events, _cursor} = Secrets.list_events(account, opts)
    Enum.map(events, &{&1.type, &1.secret_name})
  end

  test "a vault reaches only the projects it is connected to", %{account: account, app: app, site: site} = context do
    unconnected = vault(context, "unconnected", ["ALONE"], [])
    vault(context, "ios", ["APP"], ["app"])
    vault(context, "shared", ["SHARED"], ["*"])

    assert unconnected.connections == []
    assert received(build(context, app)) == {["APP", "SHARED"], false}
    assert received(build(context, site)) == {["SHARED"], false}
    # It is neither used nor refused by builds it isn't for.
    assert log(account, vault_name: "unconnected") == [{"secret_created", "ALONE"}, {"vault_created", nil}]

    # Deleting the project takes the connection along, and doesn't widen it.
    Repo.delete!(app)
    assert received(build(context, site)) == {["SHARED"], false}
    assert {:ok, %{connections: []}} = Secrets.get_vault_by_name(account, "ios")
  end

  test "delivery resolves the current value for an earlier build", context do
    vault = vault(context, "ios", ["TOKEN"], ["app"])
    earlier = build(context, context.app)
    assert {:ok, _} = Secrets.change_value(vault, "TOKEN", "new-fixture", context.actor)
    assert {:ok, %{"TOKEN" => "new-fixture"}, false} = Secrets.deliver(earlier, job())
  end

  test "only builds that someone who manages secrets started while signed in receive them", context do
    %{account: account, organization: organization, app: app} = context
    vault(context, "ios", ["TOKEN"], ["app"])

    member = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(member, organization, role: :user)
    # Someone who lost the role while the build waited.
    demoted = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(demoted, organization, role: :admin)
    assert received(build(context, app, %{created_by_user_id: demoted.id})) == {["TOKEN"], false}
    {:ok, _} = Accounts.update_user_role_in_organization(demoted, organization, :user, may_change_admins: true)

    for attrs <- [
          # An agent acting for the admin.
          %{receives_secrets: false},
          # A token, or an agent with an identity of its own.
          %{created_by_user_id: nil},
          %{created_by_user_id: member.id},
          %{created_by_user_id: demoted.id}
        ] do
      assert received(build(context, app, attrs)) == {[], true}
    end

    # There is nothing to explain to a build of a project without secrets.
    assert received(build(context, context.site, %{receives_secrets: false})) == {[], false}
    assert length(log(account, type: "refused")) == 4
  end

  describe "workflows" do
    setup %{account: account} do
      account_id = account.id
      stub(Environment, :runners_available?, fn -> true end)
      # The flag cache is VM-wide, so enabling :ci for real would race other async tests.
      stub(FunWithFlags, :enabled?, fn
        :ci, [for: actor] -> actor.id == account_id
        flag, opts -> call_original(FunWithFlags, :enabled?, [flag, opts])
      end)

      stub(VCS, :get_github_app_installation_for_account, fn _ -> {:ok, %GitHubAppInstallation{installation_id: "1"}} end)
      github(%{"acme/app" => 1, "acme/site" => 2})
      :ok
    end

    # The repositories Tuist's GitHub App is installed for, with their IDs.
    defp github(repositories) do
      stub(VCS, :installation_repository, fn _installation, name ->
        case Enum.find(repositories, fn {full_name, _id} -> full_name == String.downcase(name) end) do
          {full_name, id} -> {:ok, %{id: id, full_name: full_name}}
          nil -> {:error, :repository_not_accessible}
        end
      end)
    end

    defp check_vault(context, name, secrets, repositories) do
      vault = vault(context, name, secrets, [])
      for repository <- repositories, do: {:ok, _} = Secrets.connect(vault, "workflows", repository, context.actor)
      {:ok, vault} = Secrets.get_vault(context.account, vault.id)
      vault
    end

    defp run(context, attrs \\ %{}) do
      struct!(Run, Map.merge(%{account_id: context.account.id, github_repository_id: 1, trusted: true}, attrs))
    end

    test "only a push to the default branch receives the repository's secrets",
         %{account: account, admin: admin} = context do
      check_vault(context, "ci", ["TOKEN"], ["Acme/App"])
      job = job()
      assert Secrets.deliver(run(context), job) == {:ok, %{"TOKEN" => "TOKEN-value"}, false}

      # A pull request, another branch or a run someone asked for, whoever that was.
      assert received(run(context, %{trusted: false})) == {[], true}
      assert received(run(context, %{trusted: false, created_by_user_id: admin.id})) == {[], true}

      assert {[%{type: "delivered", feature: "workflows", repository: "acme/app", project: nil} = event | _], _} =
               Secrets.list_events(account)

      assert event.workflow_job_id == job.workflow_job_id
      # What pull requests go without would bury the rest of the log.
      assert log(account, type: "refused") == []
      assert Secrets.delivered_values(account, job.workflow_job_id) == {:ok, ["TOKEN-value"]}
      assert Secrets.delivered_values(account, job().workflow_job_id) == {:ok, []}
    end

    test "a job is known to hold a value that was changed or deleted since", %{actor: actor} = context do
      vault = check_vault(context, "ci", ["KEPT", "CHANGED", "DELETED"], ["acme/app"])
      job = job()
      {:ok, _values, false} = Secrets.deliver(run(context), job)
      refute Secrets.changed_since_delivery?(job.workflow_job_id)

      # Everything here is one transaction, whose events share its time.
      later = DateTime.add(DateTime.utc_now(), 1, :minute)
      {:ok, _} = Secrets.put_secret(vault, "CHANGED", "new", actor)
      Repo.update_all(from(e in Secrets.Event, where: e.type == "value_changed"), set: [inserted_at: later])
      assert Secrets.changed_since_delivery?(job.workflow_job_id)

      Repo.delete_all(from(e in Secrets.Event, where: e.type == "value_changed"))
      refute Secrets.changed_since_delivery?(job.workflow_job_id)
      {:ok, _} = Secrets.delete_secret(vault, "DELETED", actor)
      assert Secrets.changed_since_delivery?(job.workflow_job_id)
    end

    test "a vault reaches only the feature and the repository it is connected to", %{app: app} = context do
      vault(context, "builds", ["BUILD"], ["*"])
      check_vault(context, "ci", ["CHECK"], ["acme/app"])

      assert received(run(context)) == {["CHECK"], false}
      assert received(build(context, app)) == {["BUILD"], false}
      assert received(run(context, %{github_repository_id: 2})) == {[], false}
      # A repository that took the name over, and a run from before Tuist kept the ID.
      assert received(run(context, %{github_repository_id: 3, repository: "acme/app"})) == {[], false}
      assert received(run(context, %{github_repository_id: nil, repository: "acme/app"})) == {[], false}

      other = AccountsFixtures.organization_fixture(preload: [:account]).account
      assert received(run(%{context | account: other})) == {[], false}
    end

    test "a vault connects to one repository at a time, which GitHub has to know", %{actor: actor} = context do
      vault = check_vault(context, "ci", ["TOKEN"], ["acme/app"])
      assert Secrets.connect(vault, "workflows", "elsewhere/app", actor) == {:error, :repository_not_accessible}
      assert Secrets.connect(vault, "workflows", "*", actor) == {:error, :repository_not_accessible}
      assert Secrets.connect(vault, "workflows", nil, actor) == {:error, :repository_not_accessible}

      # Tokens and agents can't widen what a secret reaches.
      assert Secrets.connect(vault, "workflows", "acme/site", Map.put(actor, :source, "mcp")) ==
               {:error, :sign_in_required}

      stub(FunWithFlags, :enabled?, fn _flag, _opts -> false end)
      assert Secrets.connect(vault, "workflows", "acme/site", actor) == {:error, :checks_unavailable}
      assert {:ok, vault} = Secrets.get_vault(context.account, vault.id)
      assert Secrets.serialize(vault).connections == %{remote_builds: [], workflows: ["acme/app"]}
    end

    test "vaults that reach the same repository can't hold the same name", %{actor: actor} = context do
      check_vault(context, "first", ["TOKEN"], ["acme/app"])
      second = check_vault(context, "second", ["TOKEN"], ["acme/site"])
      # The same name for another feature is fine.
      vault(context, "builds", ["TOKEN"], ["*"])

      assert Secrets.connect(second, "workflows", "acme/app", actor) == {:error, {:name_conflict, "TOKEN", "first"}}
    end

    test "disconnecting a name takes every repository that had it away", %{actor: actor} = context do
      vault = check_vault(context, "ci", ["TOKEN"], ["acme/app"])
      github(%{"acme/app" => 3})
      {:ok, _} = Secrets.connect(vault, "workflows", "acme/app", actor)

      # Even once GitHub no longer knows it.
      github(%{})
      assert {:ok, %{connections: []}} = Secrets.disconnect(vault, "workflows", "Acme/App", actor)
      assert received(run(context)) == {[], false}
      assert Secrets.disconnect(vault, "workflows", "acme/app", actor) == {:error, :not_connected}
    end
  end

  test "each delivery and refusal is in the log with its job", %{account: account, admin: admin, app: app} = context do
    vault(context, "ios", ["TOKEN"], ["app"])

    first = job()
    assert Secrets.deliver(build(context, app), first) == {:ok, %{"TOKEN" => "TOKEN-value"}, false}
    second = job()
    assert Secrets.deliver(build(context, app, %{receives_secrets: false}), second) == {:ok, %{}, true}

    {[refused, delivered | _], _cursor} = Secrets.list_events(account)

    assert %{
             type: "delivered",
             vault_name: "ios",
             secret_name: "TOKEN",
             feature: "remote_builds",
             repository: "acme/app",
             project: "app",
             commit_sha: "abc123"
           } = delivered

    assert delivered.workflow_job_id == first.workflow_job_id
    assert Secrets.user_name(delivered) == admin.account.name
    assert {refused.type, refused.workflow_job_id} == {"refused", second.workflow_job_id}

    assert Secrets.delivered?(first.workflow_job_id)
    refute Secrets.delivered?(second.workflow_job_id)
    assert [%{secrets: [%{last_used_at: %DateTime{}}]}] = Secrets.list_vaults(account)
    refute inspect(Secrets.list_events(account)) =~ "TOKEN-value"
  end

  test "a delivery the log can't store hands nothing over", %{account: account, app: app} = context do
    vault(context, "ios", ["TOKEN"], ["app"])
    # Longer than the column, so PostgreSQL refuses the entry.
    job = job(%{commit_sha: String.duplicate("a", 300)})

    assert Secrets.deliver(build(context, app), job) == {:error, :secrets_unavailable}
    assert log(account, type: "delivered") == []
  end

  test "a value only opens for its own secret and account", %{account: account, app: app} = context do
    other = AccountsFixtures.organization_fixture(creator: context.admin, preload: [:account]).account
    other_project = ProjectsFixtures.project_fixture(account_id: other.id)
    %{secrets: [hidden]} = vault(context, "hidden", ["HIDDEN"], [])
    %{secrets: [own]} = own_vault = vault(context, "own", ["OWN"], ["*"])
    %{secrets: [theirs]} = vault(%{context | account: other}, "theirs", ["THEIRS"], ["*"])
    deliver = &Secrets.deliver(build(context, &1), job())

    assert deliver.(app) == {:ok, %{"OWN" => "OWN-value"}, false}
    assert deliver.(other_project) == {:ok, %{"THEIRS" => "THEIRS-value"}, false}

    # Someone who can write to the table copies a value into a secret they can use.
    %{encrypted_value: copied} = Repo.get!(Secret, hidden.id)
    refute copied =~ "HIDDEN-value"
    Repo.update_all(from(s in Secret, where: s.id in ^[own.id, theirs.id]), set: [encrypted_value: copied])

    assert deliver.(app) == {:error, :secrets_unavailable}
    assert deliver.(other_project) == {:error, :secrets_unavailable}
    assert length(log(account, type: "delivered")) == 1

    # Renaming the account changes nothing.
    {:ok, _} = Secrets.put_secret(own_vault, "OWN", "new", context.actor)
    {:ok, _} = account |> Ecto.Changeset.change(name: "renamed-#{account.id}") |> Repo.update()
    assert deliver.(app) == {:ok, %{"OWN" => "new"}, false}
  end

  test "vaults that reach the same project can't hold the same name", %{account: account, app: app} = context do
    %{actor: actor} = context
    first = vault(context, "first", ["TOKEN"], ["app"])
    # Apart, the same name is fine.
    second = vault(context, "second", ["TOKEN"], ["site"])

    for project <- ["app", "*"] do
      assert {:error, {:name_conflict, "TOKEN", "first"} = reason} =
               Secrets.connect(second, "remote_builds", project, actor)

      assert Secrets.error_message(reason) =~ ~s(The vault "first" also has a secret named TOKEN)
    end

    # Nor by adding the secret once both are connected, or by connecting the other to everything.
    {:ok, _} = Secrets.put_secret(second, "OTHER", "x", actor)
    everywhere = vault(context, "everywhere", [], ["*"])
    assert {:error, {:name_conflict, "OTHER", "second"}} = Secrets.put_secret(everywhere, "OTHER", "x", actor)
    assert {:error, {:name_conflict, "TOKEN", "second"}} = Secrets.connect(first, "remote_builds", "*", actor)

    # What was refused left nothing behind.
    assert {:ok, %{secrets: []}} = Secrets.get_vault(account, everywhere.id)
    assert {:ok, %{connections: [%{project: %{name: "site"}}]}} = Secrets.get_vault(account, second.id)
    assert log(account, vault_id: everywhere.id) == [{"connected", nil}, {"vault_created", nil}]
    assert Secrets.deliver(build(context, app), job()) == {:ok, %{"TOKEN" => "TOKEN-value"}, false}

    # Another account's vaults don't count.
    other = AccountsFixtures.organization_fixture(creator: context.admin, preload: [:account]).account
    assert %{secrets: [_], connections: [_]} = vault(%{context | account: other}, "first", ["TOKEN"], ["*"])
  end

  test "changes are in the log with who made them", %{account: account, admin: admin} = context do
    vault = vault(context, "ios", ["TOKEN"], ["app"])
    actor = Secrets.actor(admin, :cli)

    # Not news.
    {:ok, _} = Secrets.connect(vault, "remote_builds", "app", actor)

    {:ok, _} = Secrets.put_secret(vault, "TOKEN", "rotated", actor)
    {:ok, _} = Secrets.disconnect(vault, "remote_builds", "app", actor)
    {:ok, _} = Secrets.delete_secret(vault, "TOKEN", actor)
    assert Secrets.delete_secret(vault, "TOKEN", actor) == {:error, :secret_not_found}
    {:ok, _} = Secrets.delete_vault(vault, actor)
    assert Secrets.delete_vault(vault, actor) == {:error, :vault_not_found}

    {events, nil} = Secrets.list_events(account, vault_name: "ios")

    assert Enum.map(events, &{&1.type, &1.secret_name, &1.project, &1.source}) == [
             {"vault_deleted", nil, nil, "cli"},
             {"secret_deleted", "TOKEN", nil, "cli"},
             {"disconnected", nil, "app", "cli"},
             {"value_changed", "TOKEN", nil, "cli"},
             {"connected", nil, "app", "dashboard"},
             {"secret_created", "TOKEN", nil, "dashboard"},
             {"vault_created", nil, nil, "dashboard"}
           ]

    assert events |> Enum.map(&Secrets.user_name/1) |> Enum.uniq() == [admin.account.name]
  end

  test "a refused change changes nothing", %{account: account, actor: actor} = context do
    ProjectsFixtures.project_fixture(name: "elsewhere")
    vault = vault(context, "ios", ["TOKEN"], [])
    before = log(account)

    refused = fn {:error, reason} -> Secrets.error_message(reason) end

    assert refused.(Secrets.create_vault(account, "ios", actor)) =~ "already taken"
    assert refused.(Secrets.create_vault(account, "a/b", actor)) =~ "must start with a letter or digit"
    assert refused.(Secrets.connect(vault, "remote_builds", nil, actor)) =~ "Project must be"
    assert refused.(Secrets.connect(vault, "remote_builds", "elsewhere", actor)) =~ "Project must be"
    assert refused.(Secrets.connect(vault, "sandboxes", "*", actor)) =~ "Feature"
    assert refused.(Secrets.put_secret(vault, "TUIST_TOKEN", "x", actor)) =~ "can't start with TUIST_"

    for name <- ~w(BASH_ENV PATH path LD_PRELOAD DYLD_INSERT_LIBRARIES GIT_SSH_COMMAND GIT_CONFIG_COUNT NODE_OPTIONS),
        do:
          assert(
            refused.(Secrets.put_secret(vault, name, "x", actor)) =~
              "Name is reserved, because it can change what a build runs"
          )

    assert refused.(Secrets.put_secret(vault, "A-B", "x", actor)) =~ "must start with a letter or underscore"
    assert refused.(Secrets.create_secret(vault, "TOKEN", "x", actor)) =~ "already taken"
    assert refused.(Secrets.change_value(vault, "MISSING", "x", actor)) =~ "no secret with this name"

    assert Secrets.list_vaults(account) == [vault]
    assert log(account) == before
  end

  test "a project is disconnected whatever the casing of its name", %{app: app, actor: actor} = context do
    vault = vault(context, "ci", ["TOKEN"], ["app"])
    assert {:ok, _vault} = Secrets.disconnect(vault, "remote_builds", String.upcase(app.name), actor)
    assert received(build(context, app)) == {[], false}
  end

  test "disconnecting what isn't connected is an error, not a false success", context do
    %{account: account, app: app, actor: actor} = context
    everywhere = vault(context, "everywhere", ["TOKEN"], ["*"])
    unconnected = vault(context, "unconnected", [], [])
    before = log(account)

    for project <- ["app", "no-such-project"] do
      assert Secrets.disconnect(everywhere, "remote_builds", project, actor) == {:error, :connected_to_all_projects}
      assert Secrets.disconnect(unconnected, "remote_builds", project, actor) == {:error, :not_connected}
    end

    assert Secrets.disconnect(unconnected, "remote_builds", "*", actor) == {:error, :not_connected}
    assert log(account) == before
    assert received(build(context, app)) == {["TOKEN"], false}
  end

  test "tokens and agents can change values and take access away, but not add a secret or connect a vault", context do
    %{account: account, admin: admin} = context
    token = %AuthenticatedAccount{account: account, scopes: [], token_id: UUIDv7.generate()}

    for {actor, index} <-
          Enum.with_index([
            Secrets.actor(token, :api),
            # Issued by an admin, or exchanged for an agent's identity.
            Secrets.actor(%{token | issued_by: admin}, :cli),
            Secrets.actor(%{token | issued_by: admin, token_id: nil}, :api),
            Secrets.actor(%{token | token_id: nil}, :mcp),
            # An agent with the admin's own rights.
            Secrets.actor(admin, :mcp)
          ]) do
      vault = vault(context, "vault-#{index}", ["KEY_#{index}"], ["app"])
      before = log(account)

      assert Secrets.put_secret(vault, "PLANTED", "x", actor) == {:error, :sign_in_required}
      assert Secrets.create_secret(vault, "PLANTED", "x", actor) == {:error, :sign_in_required}
      assert Secrets.connect(vault, "remote_builds", "site", actor) == {:error, :sign_in_required}
      assert Secrets.connect(vault, "remote_builds", "*", actor) == {:error, :sign_in_required}
      assert log(account) == before
      assert Secrets.get_vault(account, vault.id) == {:ok, vault}

      assert {:ok, _} = Secrets.put_secret(vault, "KEY_#{index}", "rotated", actor)
      assert {:ok, %{connections: []}} = Secrets.disconnect(vault, "remote_builds", "app", actor)
      assert {:ok, %{secrets: []}} = Secrets.delete_secret(vault, "KEY_#{index}", actor)
    end
  end

  test "what can no longer be used also leaves the table the previous release reads", context do
    %{account: account, actor: actor} = context
    {:ok, value} = Tuist.Vault.Binary.dump("old")
    now = DateTime.utc_now(:second)

    # As the migration leaves them: the same IDs in both tables.
    copy = fn vault ->
      for secret <- vault.secrets do
        row = %{id: UUIDv7.dump!(secret.id), account_id: account.id, name: secret.name}
        Repo.insert_all("runner_secrets", [Map.merge(row, %{value: value, inserted_at: now, updated_at: now})])
      end

      vault
    end

    changed = copy.(vault(context, "changed", ["GONE", "ROTATED", "KEPT"], []))
    disconnected = copy.(vault(context, "disconnected", ["DISCONNECTED"], ["app"]))
    deleted = copy.(vault(context, "deleted", ["DELETED"], []))

    {:ok, _} = Secrets.delete_secret(changed, "GONE", actor)
    {:ok, _} = Secrets.put_secret(changed, "ROTATED", "new", actor)
    {:ok, _} = Secrets.disconnect(disconnected, "remote_builds", "app", actor)
    {:ok, _} = Secrets.delete_vault(deleted, actor)

    assert Repo.all(from(s in "runner_secrets", where: s.account_id == ^account.id, select: s.name)) == ["KEPT"]
  end

  test "only admins and tokens granted the scope by name reach secrets", context do
    %{account: account, admin: admin} = context
    member = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(member, context.organization, role: :user)

    allowed = fn subject ->
      for a <- [:secrets_read, :secrets_update], Authorization.authorize(a, subject, account) == :ok, do: a
    end

    token = &%AuthenticatedAccount{account: account, scopes: &1, all_projects: true, token_id: UUIDv7.generate()}

    assert allowed.(admin) == [:secrets_read, :secrets_update]
    assert allowed.(member) == []
    assert allowed.(token.(["account:secrets:read"])) == [:secrets_read]
    assert allowed.(token.(["account:secrets:write"])) == [:secrets_read, :secrets_update]
    assert allowed.(token.(["ci", "account:runners:write", "account:remote_builds:write"])) == []
    # One limited to some projects, as secrets belong to the whole account.
    assert allowed.(%{token.(["account:secrets:write"]) | all_projects: false, project_ids: [1]}) == []
    # One exchanged for a job's or an agent's identity, whatever it names.
    assert allowed.(%{token.(["account:secrets:write"]) | token_id: nil}) == []

    # Whoever creates a token can only give it what they hold.
    scopes = ["account:secrets:read", "account:secrets:write"]
    assert TokenGrants.grantable_scopes(admin, account, scopes) == scopes
    assert TokenGrants.grantable_scopes(member, account, scopes) == []
  end
end
