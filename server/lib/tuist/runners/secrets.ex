defmodule Tuist.Runners.Secrets do
  @moduledoc """
  An account's build secrets: the credentials its remote builds
  (`Tuist.Runners.RemoteBuilds`) need for private dependencies, such as a
  token a `prepare` script writes to `~/.netrc` before fetching private
  packages or submodules.

  A remote build receives every secret of its account as an environment
  variable when a runner claims it, so a changed secret applies to builds
  already queued. The runner masks the values in the job's log. Values are
  encrypted at rest and never read back through the API.
  """

  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Repo
  alias Tuist.Runners.Secrets.Secret

  @max_secrets 100

  @doc "The account's secrets, by name, without their values."
  def list(%Account{id: account_id}) do
    Repo.all(
      from(s in Secret,
        where: s.account_id == ^account_id,
        order_by: [asc: s.name],
        select: struct(s, [:id, :name, :inserted_at, :updated_at])
      )
    )
  end

  @doc """
  Creates or replaces the account's secret `name`. Returns `{:ok, secret}`,
  `{:error, :limit_reached}` once the account has #{@max_secrets}, or
  `{:error, changeset}` for a name that is not an environment variable name,
  is reserved (`TUIST_…`) or a value that is empty or too long.
  """
  def put(%Account{id: account_id}, name, value) do
    case Repo.get_by(Secret, account_id: account_id, name: name) do
      nil ->
        if Repo.aggregate(from(s in Secret, where: s.account_id == ^account_id), :count) >= @max_secrets do
          {:error, :limit_reached}
        else
          %Secret{} |> Secret.changeset(%{account_id: account_id, name: name, value: value}) |> Repo.insert()
        end

      secret ->
        secret |> Secret.changeset(%{value: value}) |> Repo.update(force: true)
    end
  end

  @doc "Deletes the account's secret `name`: `:ok` or `{:error, :not_found}`."
  def delete(%Account{id: account_id}, name) do
    case Repo.delete_all(from(s in Secret, where: s.account_id == ^account_id and s.name == ^name)) do
      {0, _} -> {:error, :not_found}
      {_count, _} -> :ok
    end
  end

  @doc "The account's secrets as a map of name to value, what its remote builds receive."
  def values(account_id) do
    from(s in Secret, where: s.account_id == ^account_id, select: {s.name, s.value})
    |> Repo.all()
    |> Map.new()
  end
end
