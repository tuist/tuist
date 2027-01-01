defmodule Tuist.Secrets do
  @moduledoc """
  An account's secrets: credentials its jobs on Tuist's machines receive as
  environment variables. They live in vaults (`Tuist.Secrets.Vault`), and a
  vault reaches nothing until it is connected (`Tuist.Secrets.Connection`).

  A connection says where secrets go. Which runs get them isn't a setting: each
  feature has one rule for the runs it trusts:

  - A remote build (`Tuist.Runners.RemoteBuilds`) runs the source its caller
    uploads, so whoever starts one can read what it receives. Only builds that
    someone who may change the secrets starts while signed in are trusted.
    Those of agents and tokens are not.
  - Workflows (`Tuist.Checks`) run what anyone who can push wrote. Only the runs of
    a push to the default branch are trusted, and never those of a pull request,
    of another branch or that someone asked for.

  For the same reason only someone signed in can add a secret or connect a
  vault. A variable can change what a build runs, as `BASH_ENV` does, so whoever
  picks its name could read the build's other secrets. Agents and tokens can
  change the values of secrets that exist, and take access away.

  A job receives the values when a runner claims it, so a change applies to
  jobs already queued.

  Two vaults that reach the same jobs can't hold secrets with the same name, so
  which value a job gets is never a guess.

  Every change and every delivery is in an append-only log
  (`Tuist.Secrets.Event`). A delivery is recorded before the job receives
  anything, and a job whose record can't be written receives nothing.

  Values are encrypted under the account's own key (`Tuist.AccountKeys`) and no
  API returns them.
  """

  import Ecto.Query

  alias Ecto.Changeset
  alias Tuist.AccountKeys
  alias Tuist.Accounts.Account
  alias Tuist.Accounts.AccountToken
  alias Tuist.Accounts.Audit
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.User
  alias Tuist.Authorization
  alias Tuist.Checks
  alias Tuist.Checks.Run
  alias Tuist.Projects.Project
  alias Tuist.Repo
  alias Tuist.Runners.RemoteBuilds.RemoteBuild
  alias Tuist.Secrets.Connection
  alias Tuist.Secrets.Event
  alias Tuist.Secrets.Secret
  alias Tuist.Secrets.Vault

  require Logger

  # Of the account, across its vaults, since a job can receive them all.
  @max_secrets 100
  @max_vaults 100
  @max_connections 100
  @page_size 20
  @without_value Secret.__schema__(:fields) -- [:encrypted_value]
  # Part of what every stored value is encrypted under: never change it.
  @key_salt "tuist-account-secret/v1"

  @doc "The account's vaults by name, with their connections and their secrets, whose values are left out."
  def list_vaults(%Account{id: account_id}),
    do: from(v in Vault, where: v.account_id == ^account_id, order_by: v.name) |> Repo.all() |> load()

  @doc "The account's vault with this ID, as in `list_vaults/1`: `{:ok, vault}` or `{:error, :vault_not_found}`."
  def get_vault(%Account{id: account_id}, id) do
    with {:ok, id} <- UUIDv7.cast(id),
         %Vault{} = vault <- Repo.get_by(Vault, id: id, account_id: account_id) do
      {:ok, load(vault)}
    else
      _ -> {:error, :vault_not_found}
    end
  end

  @doc "The account's vault with this name, as `get_vault/2`."
  def get_vault_by_name(%Account{id: account_id}, name) do
    case Repo.get_by(Vault, account_id: account_id, name: name) do
      %Vault{} = vault -> {:ok, load(vault)}
      nil -> {:error, :vault_not_found}
    end
  end

  defp load(vaults) do
    used =
      from(e in Event,
        where: e.secret_id == parent_as(:secret).id and e.type == "delivered",
        order_by: [desc: e.id],
        limit: 1,
        select: %{at: e.inserted_at}
      )

    secrets =
      from(s in Secret,
        as: :secret,
        left_lateral_join: u in subquery(used),
        on: true,
        order_by: s.name,
        select: struct(s, @without_value),
        select_merge: %{last_used_at: u.at}
      )

    connections =
      from(c in Connection,
        left_join: p in assoc(c, :project),
        order_by: [desc: c.feature, desc: c.everywhere, asc: p.name, asc: c.repository],
        preload: [project: p]
      )

    Repo.preload(vaults, [secrets: secrets, connections: connections], force: true)
  end

  @doc """
  Who a change is recorded for: the `subject` that asked for it, and the
  `source` it came through (`:dashboard`, `:cli`, `:api` or `:mcp`).
  """
  def actor(subject, source),
    do: Map.merge(identity(subject), %{source: to_string(source), audit: Audit.describe(subject)})

  defp identity(%User{id: id}), do: %{user_id: id}

  defp identity(%AuthenticatedAccount{issued_by: %User{id: id}, token_id: token_id}),
    do: %{user_id: id, token_id: token_id}

  defp identity(%AuthenticatedAccount{token_id: token_id}) do
    # The name is kept, since the token can be deleted.
    name = token_id && Repo.one(from(t in AccountToken, where: t.id == ^token_id, select: t.name))
    %{token_id: token_id, token_name: name}
  end

  # The rule a build's `receives_secrets` follows: a person's own session, not a
  # token or an agent acting for them. `actor/2` leaves `token_id` out only for a
  # person, and what comes through MCP is an agent's whoever it acts for.
  defp require_person(%{token_id: _}), do: Repo.rollback(:sign_in_required)
  defp require_person(%{source: "mcp"}), do: Repo.rollback(:sign_in_required)
  defp require_person(%{user_id: _}), do: :ok

  @doc """
  Creates an empty vault that reaches nothing. Like every change here, returns
  `{:ok, vault}` or `{:error, reason}`, which `error_message/1` explains.
  """
  def create_vault(%Account{id: account_id}, name, actor) do
    change(account_id, fn vaults ->
      if length(vaults) >= @max_vaults, do: Repo.rollback(:vault_limit_reached)
      vault = %Vault{} |> Vault.changeset(%{account_id: account_id, name: name}) |> Repo.insert() |> ok!()
      record(vault, "vault_created", actor)
      vault
    end)
  end

  @doc "Deletes the vault with its secrets and connections. Its log stays."
  def delete_vault(%Vault{} = vault, actor) do
    change(vault, fn vault ->
      forget_previous(vault)
      record(vault, "vault_deleted", actor)
      Repo.delete!(vault)
    end)
  end

  @doc """
  Lets jobs of `feature` receive the vault's secrets. `target` is the handle of
  a project for `remote_builds`, or `*` for all of them, and the `owner/name` of
  a GitHub repository for `workflows`. Connecting it again changes nothing. Only
  someone signed in can.
  """
  def connect(%Vault{} = vault, feature, target, actor) do
    # A repository is read from GitHub, so before the transaction.
    with {:ok, attrs} <- target(vault, feature, target), do: connect(vault, attrs, actor)
  end

  defp connect(vault, attrs, actor) do
    change(vault, fn vault ->
      wanted =
        %Connection{vault_id: vault.id}
        |> Connection.changeset(attrs)
        |> Changeset.apply_action(:insert)
        |> ok!()
        |> Repo.preload(:project)

      connections = Repo.all(Ecto.assoc(vault, :connections))

      cond do
        Enum.any?(connections, &same_target?(&1, wanted)) ->
          :ok

        length(connections) >= @max_connections ->
          Repo.rollback(:connection_limit_reached)

        true ->
          require_person(actor)
          Repo.insert!(wanted)
          record(vault, "connected", Map.merge(actor, event_target(wanted)))
          refuse_conflicts(vault)
      end

      vault
    end)
  end

  @doc """
  Takes a connection, named as in `connect/4`, from the vault. One it doesn't
  have is an error, so that nobody believes they took access away when they
  didn't.
  """
  def disconnect(%Vault{} = vault, feature, target, actor) do
    change(vault, fn vault ->
      connections = vault |> Ecto.assoc(:connections) |> Repo.all() |> Repo.preload(:project)

      # Two repositories can have had the same name, and both have to go.
      case Enum.filter(connections, &(&1.feature == feature and named?(&1, target))) do
        [] ->
          Repo.rollback(
            if Enum.any?(connections, &(&1.everywhere and &1.feature == feature)),
              do: :connected_to_all_projects,
              else: :not_connected
          )

        found ->
          for connection <- found do
            Repo.delete!(connection)
            record(vault, "disconnected", Map.merge(actor, event_target(connection)))
          end
      end

      forget_previous(vault)
      vault
    end)
  end

  @doc "Logs that a project about to be deleted takes its connections with it. Call it in the deletion's transaction."
  def project_deleted(%Project{} = project, actor) do
    connections = Repo.all(from(c in Connection, where: c.project_id == ^project.id, preload: :vault))

    for connection <- connections do
      record(
        connection.vault,
        "disconnected",
        Map.merge(actor || %{source: "system"}, %{feature: connection.feature, project: project.name})
      )
    end
  end

  defp target(%Vault{account_id: account_id}, "workflows", repository) do
    with {:ok, repository} <- Account |> Repo.get!(account_id) |> Checks.repository(repository),
         do: {:ok, %{feature: "workflows", github_repository_id: repository.id, repository: repository.full_name}}
  end

  defp target(_vault, feature, "*"), do: {:ok, %{feature: feature, everywhere: true}}

  defp target(%Vault{account_id: account_id}, feature, project) do
    id =
      is_binary(project) &&
        Repo.one(from(p in Project, where: p.account_id == ^account_id and p.name == ^project, select: p.id))

    {:ok, %{feature: feature, project_id: id || nil}}
  end

  defp same_target?(a, b) do
    fields = [:feature, :everywhere, :project_id, :github_repository_id]
    Map.take(a, fields) == Map.take(b, fields)
  end

  # GitHub's names don't tell upper from lower case.
  defp named?(%Connection{feature: "workflows", repository: name}, target),
    do: is_binary(target) and String.downcase(name) == String.downcase(target)

  # Nor do project names.
  defp named?(connection, target),
    do: is_binary(target) and String.downcase(connection_target(connection)) == String.downcase(target)

  defp event_target(%Connection{feature: "workflows"} = connection),
    do: %{feature: "workflows", repository: connection.repository}

  defp event_target(connection), do: %{feature: connection.feature, project: connection_target(connection)}

  @doc "Creates the vault's secret `name`, which only someone signed in can, or changes its value."
  def put_secret(%Vault{} = vault, name, value, actor), do: set(vault, name, value, actor, :replace)

  @doc "Creates the vault's secret `name`, and never changes one it has."
  def create_secret(%Vault{} = vault, name, value, actor), do: set(vault, name, value, actor, :refuse)

  @doc "Changes the value of the vault's secret `name`, and never creates it."
  def change_value(%Vault{} = vault, name, value, actor) do
    set(vault, name, value, actor, :require)
  end

  @doc "Deletes the vault's secret `name`: `{:error, :secret_not_found}` when it has none. Its log stays."
  def delete_secret(%Vault{} = vault, name, actor) do
    change(vault, fn vault ->
      secret = find_secret(vault, name) || Repo.rollback(:secret_not_found)
      forget_previous(secret)
      record(secret, vault, "secret_deleted", actor)
      Repo.delete!(secret)
      vault
    end)
  end

  defp set(%Vault{} = vault, name, value, actor, existing) do
    account = Repo.get!(Account, vault.account_id)

    # The account's key is created outside the transaction, which losing the
    # race to create it would abort.
    case AccountKeys.ensure_active_key(account) do
      {:ok, key} ->
        change(vault, fn vault ->
          case {find_secret(vault, name), existing} do
            {nil, :require} -> Repo.rollback(:secret_not_found)
            {%Secret{}, mode} when mode != :refuse -> set_value(vault, name, account, key, value, actor)
            _ -> insert_secret(vault, name, account, key, value, actor)
          end

          vault
        end)

      {:error, reason} ->
        Logger.error("secrets: account #{account.id} has no usable key: #{inspect(reason)}")
        {:error, :encryption_unavailable}
    end
  end

  defp insert_secret(vault, name, account, key, value, actor) do
    require_person(actor)

    if Repo.aggregate(from(s in Secret, where: s.account_id == ^account.id), :count) >= @max_secrets,
      do: Repo.rollback(:limit_reached)

    secret =
      %Secret{id: UUIDv7.generate()}
      |> Secret.changeset(%{account_id: account.id, vault_id: vault.id, name: name, value: value})
      |> encrypt(account, key)
      |> Repo.insert()
      |> ok!()

    record(secret, vault, "secret_created", actor)
    refuse_conflicts(vault)
  end

  defp set_value(vault, name, account, key, value, actor) do
    secret =
      vault
      |> find_secret(name)
      |> Secret.changeset(%{value: value})
      |> encrypt(account, key)
      |> Repo.update()
      |> ok!()

    forget_previous(secret)
    record(secret, vault, "value_changed", actor)
  end

  defp find_secret(%Vault{id: vault_id}, name), do: Repo.get_by(Secret, vault_id: vault_id, name: to_string(name))

  defp encrypt(%Changeset{valid?: false} = changeset, _account, _key), do: changeset

  defp encrypt(changeset, account, key) do
    value = Changeset.fetch_change!(changeset, :value)

    case AccountKeys.seal(account, key, value, @key_salt, changeset.data.id) do
      {:ok, sealed} ->
        Changeset.change(changeset, encrypted_value: sealed, key_version: key.version)

      {:error, reason} ->
        Logger.error("secrets: can't encrypt for account #{account.id}: #{inspect(reason)}")
        Repo.rollback(:encryption_unavailable)
    end
  end

  # Two vaults that a job would both receive, with a secret of the same name.
  defp refuse_conflicts(%Vault{} = vault) do
    conflict =
      Repo.one(
        from(s in Secret,
          join: c in Connection,
          on: c.vault_id == s.vault_id,
          join: other in Secret,
          on: other.account_id == s.account_id and other.name == s.name and other.vault_id != s.vault_id,
          join: oc in Connection,
          on:
            oc.vault_id == other.vault_id and oc.feature == c.feature and
              (oc.everywhere or c.everywhere or oc.project_id == c.project_id or
                 oc.github_repository_id == c.github_repository_id),
          join: ov in assoc(other, :vault),
          where: s.vault_id == ^vault.id,
          order_by: [s.name, ov.name],
          limit: 1,
          select: {s.name, ov.name}
        )
      )

    with {secret, other} <- conflict, do: Repo.rollback({:name_conflict, secret, other})
  end

  # Servers of the previous release still read the copies the migration left in
  # `runner_secrets`, under the same IDs, for every project. A credential that
  # was replaced, deleted or disconnected must not live on there.
  defp forget_previous(%Secret{id: id}),
    do: Repo.delete_all(from(s in "runner_secrets", where: s.id == type(^id, UUIDv7)))

  defp forget_previous(%Vault{id: id}) do
    secrets = from(s in Secret, where: s.vault_id == ^id, select: s.id)
    Repo.delete_all(from(s in "runner_secrets", where: s.id in subquery(secrets)))
  end

  defp change(%Vault{id: id, account_id: account_id}, fun),
    do: change(account_id, fn vaults -> fun.(Enum.find(vaults, &(&1.id == id)) || Repo.rollback(:vault_not_found)) end)

  # The change and its entry in the log are stored together or not at all.
  # Changes to an account's vaults wait for each other, since `refuse_conflicts/1`
  # reads all of them. A new vault conflicts with none, as it is empty.
  defp change(account_id, fun) do
    result =
      Repo.transaction(fn ->
        fun.(Repo.all(from(v in Vault, where: v.account_id == ^account_id, order_by: v.id, lock: "FOR UPDATE")))
      end)

    with {:ok, vault} <- result do
      if Ecto.get_meta(vault, :state) == :deleted, do: {:ok, vault}, else: {:ok, load(vault)}
    end
  end

  defp ok!({:ok, result}), do: result
  defp ok!({:error, reason}), do: Repo.rollback(reason)

  @doc "The handles of the account's projects, which a connection can name."
  def projects(%Account{id: account_id}),
    do: Repo.all(from(p in Project, where: p.account_id == ^account_id, order_by: p.name, select: p.name))

  @doc "What a connection names, as `connect/4` takes it: a project's handle, `*` or a repository."
  def connection_target(%Connection{repository: name}) when is_binary(name), do: name
  def connection_target(%Connection{everywhere: true}), do: "*"
  def connection_target(%Connection{project: %Project{name: name}}), do: name

  # Every change is also in the account's audit log (`Tuist.Accounts.Audit`),
  # next to its other settings.
  defp record(%Vault{} = vault, type, attrs) do
    {audit_actor, attrs} = Map.pop(attrs, :audit)
    fields = %{account_id: vault.account_id, vault_id: vault.id, vault_name: vault.name, type: type}
    event = Repo.insert!(struct!(Event, Map.merge(attrs, fields)))

    {action, resource_type} = audited(type)

    metadata =
      event
      |> Map.take([:vault_name, :project, :repository, :feature, :source])
      |> Map.put(:name, event.secret_name || event.vault_name)
      |> Map.reject(fn {_key, value} -> is_nil(value) end)
      |> Map.new(fn {key, value} -> {to_string(key), value} end)

    Audit.record!(event.account_id, action, resource_type, event.secret_id || event.vault_id, audit_actor, metadata)
    event
  end

  defp audited("vault_created"), do: {"created", "vault"}
  defp audited("vault_deleted"), do: {"deleted", "vault"}
  defp audited("connected"), do: {"connected", "vault"}
  defp audited("disconnected"), do: {"disconnected", "vault"}
  defp audited("secret_created"), do: {"created", "vault_secret"}
  defp audited("value_changed"), do: {"updated", "vault_secret"}
  defp audited("secret_deleted"), do: {"deleted", "vault_secret"}

  defp record(%Secret{} = secret, vault, type, attrs),
    do: record(vault, type, Map.merge(attrs, %{secret_id: secret.id, secret_name: secret.name}))

  @doc """
  What the claimed job of a remote build or a workflow run receives, once the log
  has it: `{:ok, values, withheld?}`, with a map of name to value, and whether
  its project or repository has secrets that it didn't get because the run isn't
  trusted. `{:error, :secrets_unavailable}` when the log can't be written or a
  value can't be decrypted. `job` is the runner job
  (`Tuist.Runners.APIJobs.Job`).
  """
  def deliver(%RemoteBuild{} = build, job) do
    %{project: project} = build = Repo.preload(build, [:account, :project, :created_by_user])
    trusted? = may_manage_secrets?(build)

    # A vault that isn't connected to this project is neither used nor refused.
    connected =
      from(c in Connection,
        where: c.feature == "remote_builds" and (c.everywhere or c.project_id == ^project.id),
        select: c.vault_id
      )

    secrets = connected_secrets(build.account_id, connected)

    details =
      Map.merge(starter(build), %{
        type: if(trusted?, do: "delivered", else: "refused"),
        feature: "remote_builds",
        project: project.name
      })

    with {:ok, values} <- decrypt(build.account, if(trusted?, do: secrets, else: [])),
         :ok <- record_all(secrets, details, job),
         do: {:ok, values, secrets != [] and not trusted?}
  end

  # Runs from before Tuist kept the repository's ID.
  def deliver(%Run{github_repository_id: nil}, _job), do: {:ok, %{}, false}

  def deliver(%Run{trusted: trusted?} = run, job) do
    run = Repo.preload(run, :account)

    connected =
      from(c in Connection,
        where: c.feature == "workflows" and c.github_repository_id == ^run.github_repository_id,
        select: c.vault_id
      )

    secrets = connected_secrets(run.account_id, connected)
    delivered = if trusted?, do: secrets, else: []
    details = Map.merge(starter(run), %{type: "delivered", feature: "workflows"})

    # The jobs of a pull request going without is what always happens, so the
    # log doesn't have it: it would bury the deliveries.
    with {:ok, values} <- decrypt(run.account, delivered),
         :ok <- record_all(delivered, details, job),
         do: {:ok, values, secrets != [] and not trusted?}
  end

  defp connected_secrets(account_id, connected) do
    Repo.all(
      from(s in Secret,
        join: v in assoc(s, :vault),
        where: v.account_id == ^account_id and v.id in subquery(connected),
        order_by: s.name,
        preload: [vault: v]
      )
    )
  end

  @doc """
  The values a job received, to mask them where it can print them: `{:ok,
  values}` or `{:error, :secrets_unavailable}`. One that was changed or deleted
  since is no longer known.
  """
  def delivered_values(_account, nil), do: {:ok, []}

  def delivered_values(%Account{} = account, workflow_job_id) do
    received =
      from(e in Event, where: e.workflow_job_id == ^workflow_job_id and e.type == "delivered", select: e.secret_id)

    secrets = Repo.all(from(s in Secret, where: s.account_id == ^account.id and s.id in subquery(received)))
    with {:ok, values} <- decrypt(account, secrets), do: {:ok, Map.values(values)}
  end

  @doc """
  Whether a secret the job received was changed or deleted since, so that
  `delivered_values/2` no longer has the value the job knows.
  """
  def changed_since_delivery?(nil), do: false

  def changed_since_delivery?(workflow_job_id) do
    Repo.exists?(
      from(e in Event,
        as: :delivery,
        where: e.workflow_job_id == ^workflow_job_id and e.type == "delivered",
        where:
          not exists(from(s in Secret, where: s.id == parent_as(:delivery).secret_id)) or
            exists(
              from(c in Event,
                where: c.secret_id == parent_as(:delivery).secret_id and c.type == "value_changed",
                where: c.inserted_at > parent_as(:delivery).inserted_at
              )
            )
      )
    )
  end

  defp decrypt(account, secrets) do
    keys = secrets |> Enum.map(& &1.key_version) |> Enum.uniq() |> Map.new(&{&1, AccountKeys.key_version(account, &1)})

    Enum.reduce_while(secrets, {:ok, %{}}, fn secret, {:ok, values} ->
      with %AccountKeys.Key{} = key <- keys[secret.key_version],
           {:ok, value} <- AccountKeys.open(account, key, secret.encrypted_value, @key_salt, secret.id) do
        {:cont, {:ok, Map.put(values, secret.name, value)}}
      else
        failure ->
          Logger.error(
            "secrets: secret #{secret.id} can't be decrypted, so the job receives nothing: #{inspect(failure)}"
          )

          {:halt, {:error, :secrets_unavailable}}
      end
    end)
  end

  defp record_all(secrets, details, job) do
    entries =
      for %{vault: vault} = secret <- secrets do
        Map.merge(details, %{
          account_id: vault.account_id,
          vault_id: vault.id,
          vault_name: vault.name,
          secret_id: secret.id,
          secret_name: secret.name,
          repository: job.repository,
          workflow_job_id: job.workflow_job_id,
          commit_sha: job.commit_sha,
          inserted_at: DateTime.utc_now()
        })
      end

    Repo.insert_all(Event, entries)
    :ok
  rescue
    error in [Postgrex.Error, DBConnection.ConnectionError] ->
      Logger.error("secrets: a delivery could not be recorded, so the job receives nothing: #{Exception.message(error)}")
      {:error, :secrets_unavailable}
  end

  defp starter(%{created_by_user_id: user_id, created_by_token_id: token_id}) do
    name = token_id && Repo.one(from(t in AccountToken, where: t.id == ^token_id, select: t.name))
    %{user_id: user_id, token_id: token_id, token_name: name}
  end

  # Asked again now, since they may have lost the role while the build waited.
  defp may_manage_secrets?(%RemoteBuild{receives_secrets: true, created_by_user: %User{} = user} = build),
    do: Authorization.authorize(:secrets_update, user, build.account) == :ok

  defp may_manage_secrets?(_build), do: false

  @doc "Whether the job has received any secret."
  def delivered?(workflow_job_id),
    do: Repo.exists?(from(e in Event, where: e.workflow_job_id == ^workflow_job_id and e.type == "delivered"))

  @doc """
  A page of the account's log, newest first, as `{events, next_cursor}`. `opts`
  takes `vault_id`, `vault_name`, `secret_name`, `type` (or a list of them), `page_size` (up to 100)
  and either `after`, the cursor of the previous page, or `page`, its number.
  """
  def list_events(%Account{id: account_id}, opts \\ []) do
    page_size = min(opts[:page_size] || @page_size, 100)

    query =
      from(e in Event,
        where: e.account_id == ^account_id,
        order_by: [desc: e.id],
        limit: ^(page_size + 1),
        offset: ^(((opts[:page] || 1) - 1) * page_size),
        preload: [user: :account]
      )

    {events, rest} =
      opts
      |> Enum.reduce(query, fn
        {_key, nil}, query -> query
        {:type, types}, query when is_list(types) -> where(query, [e], e.type in ^types)
        {key, value}, query when key in [:vault_id, :vault_name, :secret_name, :type] -> where(query, ^[{key, value}])
        {:after, cursor}, query -> where(query, [e], e.id < ^cursor)
        _option, query -> query
      end)
      |> Repo.all()
      |> Enum.split(page_size)

    {events, if(rest != [], do: List.last(events).id)}
  end

  @doc """
  A vault as the API and MCP return it. Its connections are an object with a key
  for each feature, so that a client can skip the ones it doesn't know.
  """
  def serialize(%Vault{} = vault) do
    targets = Enum.group_by(vault.connections, & &1.feature, &connection_target/1)

    %{
      name: vault.name,
      connections: %{remote_builds: targets["remote_builds"] || [], workflows: targets["workflows"] || []},
      secrets: Enum.map(vault.secrets, &Map.take(&1, [:name, :last_used_at, :updated_at]))
    }
  end

  @doc "An entry of the log as the API and MCP return it."
  def serialize_event(%Event{} = event) do
    event
    |> Map.take(
      ~w(id type vault_name secret_name source token_name feature repository project workflow_job_id commit_sha inserted_at)a
    )
    |> Map.put(:user, user_name(event))
  end

  @doc "The account handle of the user an entry names, or nil."
  def user_name(%Event{user: %User{account: %Account{name: name}}}), do: name
  def user_name(%Event{}), do: nil

  @doc "What to tell whoever asked for a change that was refused."
  def error_message(:limit_reached), do: "The account already has #{@max_secrets} secrets."
  def error_message(:vault_limit_reached), do: "The account already has #{@max_vaults} vaults."
  def error_message(:connection_limit_reached), do: "The vault already has #{@max_connections} connections."
  def error_message(:encryption_unavailable), do: "The secret could not be encrypted, so it was not saved."
  def error_message(:vault_not_found), do: "The account has no vault with this name."
  def error_message(:secret_not_found), do: "The vault has no secret with this name."
  def error_message(:not_connected), do: "The vault isn't connected to it."

  def error_message(:repository_not_accessible),
    do: "Tuist's GitHub App isn't installed for this repository, so the vault can't be connected to its workflows."

  def error_message(reason) when reason in [:checks_unavailable, :github_not_connected, :github_unavailable],
    do: Checks.error_message(reason)

  def error_message(:connected_to_all_projects),
    do: "The vault is connected to all projects, not to this one by name, so its remote builds still receive the secrets."

  def error_message(:sign_in_required),
    do:
      "Only someone signed in can add a secret or connect a vault, on the dashboard or with the Tuist CLI. Tokens and agents can change the values of existing secrets."

  def error_message({:name_conflict, secret, vault}),
    do: ~s(The vault "#{vault}" also has a secret named #{secret}, and the same jobs would receive both.)

  def error_message(%Changeset{} = changeset) do
    changeset
    |> Changeset.traverse_errors(fn {message, opts} ->
      Enum.reduce(opts, message, fn {key, value}, message ->
        if is_binary(value) or is_number(value), do: String.replace(message, "%{#{key}}", to_string(value)), else: message
      end)
    end)
    |> Enum.map_join("; ", fn {field, messages} -> "#{Phoenix.Naming.humanize(field)} #{Enum.join(messages, ", ")}" end)
  end
end
