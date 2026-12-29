defmodule Tuist.Accounts.SSHConnection do
  @moduledoc """
  A protected workspace requires a browser sign-in for this SSH transport.
  Pending links last ten minutes. Approval alone grants nothing: the terminal
  must return the browser's code. Confirmation lasts at most eight hours and
  never outlives the key, membership or approving browser session.
  """
  use Ecto.Schema

  import Ecto.Query

  alias Tuist.Accounts
  alias Tuist.Accounts.Account
  alias Tuist.Accounts.Role
  alias Tuist.Accounts.UserMFA
  alias Tuist.Accounts.UserRole
  alias Tuist.Accounts.UserSSHKey
  alias Tuist.Accounts.UserToken
  alias Tuist.Repo

  require Logger

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "ssh_connections" do
    belongs_to :key, UserSSHKey, type: :binary_id
    belongs_to :role, Role
    belongs_to :session, UserToken
    field :transport_hash, :binary
    field :confirmation_hash, :binary
    field :confirmed_at, :utc_datetime
    field :expires_at, :utc_datetime
  end

  def start(%{connection_token: token} = key, account) when is_binary(token) and byte_size(token) >= 32 do
    with {:ok, org} <- Accounts.get_organization_by_id(account.organization_id, preload: []),
         %Role{} = role <- Accounts.get_user_role_in_organization(key.user, org) do
      Repo.delete_all(from c in __MODULE__, where: c.expires_at <= ^now())

      %__MODULE__{key_id: key.id, role_id: role.id, transport_hash: hash(token), expires_at: DateTime.add(now(), 600)}
      |> Ecto.Changeset.change()
      |> Ecto.Changeset.foreign_key_constraint(:key_id)
      |> Ecto.Changeset.foreign_key_constraint(:role_id)
      |> Repo.insert()
      |> tap(fn
        {:ok, request} ->
          Logger.info(
            "ssh connection started: #{request.id}, user #{key.user_id}, key #{key.fingerprint}, account #{account.id}"
          )

        _ ->
          :ok
      end)
    else
      _ -> {:error, :not_found}
    end
  end

  def start(_, _), do: {:error, :not_found}

  defp current(user_id) do
    from c in __MODULE__,
      join: k in assoc(c, :key),
      join: r in assoc(c, :role),
      join: m in UserRole,
      on: m.role_id == r.id and m.user_id == k.user_id,
      join: a in Account,
      as: :account,
      on: a.organization_id == r.resource_id,
      where: k.user_id == ^user_id and r.resource_type == "Organization" and c.expires_at > ^now()
  end

  def pending(id, handle, user) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} ->
        Repo.one(
          from [c, k, ..., a] in current(user.id),
            where: c.id == ^uuid and is_nil(c.confirmed_at) and a.name == ^handle,
            select: %{id: c.id, fingerprint: k.fingerprint, account: a}
        )

      _ ->
        nil
    end
  end

  def approve(id, handle, session, remote_ip \\ nil) do
    with %UserToken{user: user} = live <- Accounts.get_user_session(session.token),
         %{account: account, fingerprint: fingerprint} <- pending(id, handle, user),
         {:ok, org} <- Accounts.get_organization_by_id(account.organization_id, preload: []),
         true <- UserToken.satisfies_policy?(live, org) do
      code = Base.encode16(:crypto.strong_rand_bytes(6))
      query = from c in __MODULE__, where: c.id == ^id and is_nil(c.confirmed_at) and c.expires_at > ^now()

      fn ->
        # Session deletion cascades to this request. Take the session lock
        # first so a concurrent logout cannot race the foreign key check.
        if Repo.one(from s in UserToken, where: s.id == ^live.id, lock: "FOR KEY SHARE", select: s.id) &&
             match?({1, _}, Repo.update_all(query, set: [session_id: live.id, confirmation_hash: hash(code)])) do
          code
        else
          Repo.rollback(:expired)
        end
      end
      |> Repo.transaction()
      |> case do
        {:ok, code} ->
          Logger.info(
            "ssh connection approved: #{id}, user #{user.id}, key #{fingerprint}, account #{account.id}, session #{live.id}, from #{remote_ip || "unknown"}"
          )

          {:ok, code}

        _ ->
          :error
      end
    else
      _ -> :error
    end
  end

  def confirm(%UserSSHKey{connection_token: token} = key, id, code) do
    uuid =
      case Ecto.UUID.cast(id) do
        {:ok, uuid} -> uuid
        :error -> nil
      end

    with true <- is_binary(uuid) and is_binary(token) and is_binary(code),
         query =
           from(c in __MODULE__,
             where: c.id == ^uuid and c.key_id == ^key.id,
             where: c.transport_hash == ^hash(token),
             where: c.expires_at > ^now() and is_nil(c.confirmed_at),
             where: c.confirmation_hash == ^hash(String.upcase(code)),
             select: c.session_id
           ),
         {1, [session_id]} <-
           Repo.update_all(query,
             set: [confirmed_at: now(), confirmation_hash: nil, expires_at: DateTime.add(now(), 8, :hour)]
           ) do
      Logger.info("ssh connection confirmed: #{uuid}, session #{session_id}, user #{key.user_id}, key #{key.fingerprint}")
      :ok
    else
      _ ->
        Logger.warning("ssh connection rejected: #{uuid || "invalid"}, user #{key.user_id}, key #{key.fingerprint}")
        :error
    end
  end

  def confirm(_, _, _), do: :error

  def proofs(%{connection_token: token} = key) when is_binary(token) do
    Repo.all(
      from([c, account: a] in current(key.user_id),
        join: s in subquery(UserToken.valid_session_query()),
        on: s.id == c.session_id,
        left_join: factor in UserMFA,
        on: factor.user_id == s.user_id,
        where: is_nil(factor.confirmed_at) or s.mfa_verified_at >= factor.confirmed_at,
        where:
          c.key_id == ^key.id and c.transport_hash == ^hash(token) and not is_nil(c.confirmed_at) and
            s.user_id == ^key.user_id,
        select:
          {a.organization_id, c.id,
           struct(s, [:auth_provider, :auth_provider_organization_id, :auth_organization_id, :mfa_verified_at])},
        distinct: true
      )
    )
  end

  # Only the previous gateway omits the transport. Remove this bridge once
  # those gateways have drained, before enabling personal registration.
  def proofs(%{connection_token: nil} = key), do: {:legacy, UserSSHKey.sign_in(key)}
  def proofs(_), do: []

  defp now, do: DateTime.truncate(Tuist.Time.utc_now(), :second)
  defp hash(value), do: :crypto.hash(:sha256, value)
end
