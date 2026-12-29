defmodule Tuist.Accounts.SSHKeyRequest do
  @moduledoc """
  A public key `ssh tuist.run` does not know yet, waiting for a member to add
  it to their profile. The terminal shows a link with a one-time code; the
  member signs in on that page, with the SSO and two-factor sign-in their
  organizations require, and approves (`approve/4`). Approving adds nothing:
  the page shows a confirmation code the member types into the waiting
  terminal, and only that terminal, which proved it holds the key, adds it
  (`confirm/3`) with the sign-in the approval recorded. A link someone else
  started and forwarded therefore never puts their key on the approver's
  profile unless the approver also hands them the confirmation code.

  A request lives ten minutes, allows five wrong confirmations, and only
  the hashes of both codes are stored.
  """
  use Ecto.Schema

  import Ecto.Query

  alias Tuist.Accounts.User
  alias Tuist.Accounts.UserMFA
  alias Tuist.Accounts.UserSSHKey
  alias Tuist.Accounts.UserToken
  alias Tuist.Repo

  require Logger

  @ttl_seconds 600
  # No vowels, so a code never spells a word; 20^8 codes for ten minutes.
  @alphabet ~c"BCDFGHJKLMNPQRSTVWXZ"
  @code_length 8
  @confirmation_length 6
  @max_confirmation_attempts 5
  # How long the terminal has to type the code after an approval, at least.
  @confirm_seconds 300

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "ssh_key_requests" do
    field :code_hash, :binary
    field :public_key, :string
    field :fingerprint, :string
    field :remote_ip, :string
    field :expires_at, :utc_datetime
    belongs_to :user, User
    field :name, :string
    field :confirmation_hash, :binary
    field :confirmation_attempts, :integer, default: 0
    field :auth_provider, :string
    field :auth_provider_organization_id, :string
    field :auth_organization_id, :integer
    field :mfa_verified_at, :utc_datetime
    field :approved_at, :utc_datetime

    timestamps(type: :utc_datetime, updated_at: false)
  end

  @doc """
  Starts a request for `public_key` (an `authorized_keys` line). Returns the
  code to show, which replaces any earlier request for the same key.
  """
  def start(public_key, remote_ip) do
    with {:ok, key, line, _comment} <- parse(public_key),
         nil <- UserSSHKey.get_by_public_key(key) do
      fingerprint = UserSSHKey.fingerprint(key)
      now = DateTime.truncate(Tuist.Time.utc_now(), :second)
      # Expired requests of any key go with it, so the table stays small.
      Repo.delete_all(from(r in __MODULE__, where: r.expires_at < ^now or r.fingerprint == ^fingerprint))

      code = generate_code(@code_length)

      request =
        Repo.insert!(%__MODULE__{
          code_hash: hash(code),
          public_key: line,
          fingerprint: fingerprint,
          remote_ip: remote_ip,
          expires_at: DateTime.add(now, @ttl_seconds, :second)
        })

      {:ok, code, request}
    else
      %UserSSHKey{} -> {:error, :already_registered}
      {:error, _} -> {:error, :invalid_public_key}
    end
  end

  @doc """
  Where the request for `public_key` under `code` stands: `:added` once the
  key is on a profile, `:approved` while it waits for the terminal's
  confirmation, `:pending` while it waits for a member, `:expired` otherwise.
  """
  def status(code, public_key) do
    case parse(public_key) do
      {:ok, key, _line, _comment} ->
        case UserSSHKey.get_by_public_key(key) do
          %UserSSHKey{} ->
            :added

          nil ->
            case pending(code, UserSSHKey.fingerprint(key)) do
              %__MODULE__{approved_at: nil} -> :pending
              %__MODULE__{} -> :approved
              nil -> :expired
            end
        end

      _ ->
        :expired
    end
  end

  @doc "The unexpired request `code` names, or nil."
  def get(code), do: pending(code, nil)

  @doc """
  Approves the request for `user`, with the sign-in of `session`, under
  `name`. Adds nothing yet: returns the confirmation code to show, which the
  waiting terminal types to add the key (`confirm/3`). Approving again, such
  as after a reload, gives a new code. The errors are
  `UserSSHKey.check_sign_in/2`'s, `:invalid_name` for a name longer than a
  key's, and `:not_found` for an unknown or expired request.
  """
  def approve(code, %User{} = user, %UserToken{} = session, name \\ nil) do
    {:ok, result} =
      Repo.transaction(fn ->
        # A revocation of the user's credentials either commits first, and the
        # session is gone, or waits and deletes this approval.
        UserMFA.lock_user(user.id)
        approve_locked(code, user, session, name)
      end)

    result
  end

  defp approve_locked(code, user, session, name) do
    with :ok <- check_name(name),
         %__MODULE__{} = request <- get(code) || {:error, :not_found},
         :ok <- UserSSHKey.check_sign_in(user, session) do
      confirmation = generate_code(@confirmation_length)
      now = DateTime.truncate(Tuist.Time.utc_now(), :second)
      # Leave the terminal time to type the code, however late the approval.
      expires_at = Enum.max([request.expires_at, DateTime.add(now, @confirm_seconds, :second)], DateTime)

      # A request deleted meanwhile (a new start for the key, a confirmation
      # that just finished, the last wrong code) updates nothing.
      {count, _} =
        Repo.update_all(from(r in __MODULE__, where: r.id == ^request.id),
          set: [
            user_id: user.id,
            name: name,
            confirmation_hash: hash(confirmation),
            confirmation_attempts: 0,
            auth_provider: session.auth_provider,
            auth_provider_organization_id: session.auth_provider_organization_id,
            auth_organization_id: session.auth_organization_id,
            mfa_verified_at: session.mfa_verified_at,
            approved_at: now,
            expires_at: expires_at
          ]
        )

      if count == 1 do
        Logger.info(
          "ssh key request approved: user #{user.id}, key #{request.fingerprint}, requested from #{request.remote_ip || "unknown"}"
        )

        {:ok, confirmation}
      else
        {:error, :not_found}
      end
    end
  end

  defp check_name(nil), do: :ok

  defp check_name(name) when is_binary(name) do
    if String.length(name) <= UserSSHKey.max_name_length(), do: :ok, else: {:error, :invalid_name}
  end

  defp check_name(_name), do: {:error, :invalid_name}

  @doc """
  Adds the approved request's key, for the terminal that started it with
  `public_key`, when `confirmation` is the code the approving page showed.
  Five wrong codes end the request; the fifth answers `:not_found`. Errors: `:not_found` (unknown, expired or
  not approved), `:invalid_confirmation`, and `UserSSHKey.add_with_sign_in/4`'s.
  """
  def confirm(code, public_key, confirmation) when is_binary(confirmation) do
    with {:ok, key, _line, _comment} <- parse(public_key),
         %__MODULE__{approved_at: %DateTime{}} = request <- pending(code, UserSSHKey.fingerprint(key)) do
      fn ->
        # The user before the request, in the order an approval and a
        # revocation of the user's credentials lock them.
        UserMFA.lock_user(request.user_id)
        redeem(request.id, confirmation)
      end
      |> Repo.transaction()
      |> case do
        {:ok, :invalid_confirmation} -> {:error, :invalid_confirmation}
        {:ok, :ended} -> {:error, :not_found}
        other -> other
      end
    else
      _ -> {:error, :not_found}
    end
  end

  def confirm(_code, _public_key, _confirmation), do: {:error, :invalid_confirmation}

  # Inside confirm/3's transaction. The row is locked so concurrent guesses
  # each count.
  defp redeem(id, confirmation) do
    request = Repo.one(from(r in __MODULE__, where: r.id == ^id, lock: "FOR UPDATE"))
    typed = hash(normalize(confirmation, @confirmation_length) || "")

    cond do
      is_nil(request) or request.confirmation_attempts >= @max_confirmation_attempts ->
        Repo.rollback(:not_found)

      not Plug.Crypto.secure_compare(typed, request.confirmation_hash) ->
        count_wrong_confirmation(request)

      true ->
        add_key(request)
    end
  end

  defp count_wrong_confirmation(request) do
    attempts = request.confirmation_attempts + 1

    if attempts >= @max_confirmation_attempts do
      Repo.delete!(request)
      Logger.info("ssh key request ended after #{attempts} wrong confirmations: key #{request.fingerprint}")
      # Committed, unlike a rollback: the request is gone, say so at once.
      :ended
    else
      Repo.update!(Ecto.Changeset.change(request, confirmation_attempts: attempts))
      :invalid_confirmation
    end
  end

  defp add_key(request) do
    user = Repo.get!(User, request.user_id)

    case UserSSHKey.add_with_sign_in(user, sign_in(request), request.public_key, request.name) do
      {:ok, added} ->
        Repo.delete!(request)
        added

      {:error, reason} ->
        Repo.rollback(reason)
    end
  end

  defp sign_in(request) do
    %UserToken{
      user_id: request.user_id,
      auth_provider: request.auth_provider,
      auth_provider_organization_id: request.auth_provider_organization_id,
      auth_organization_id: request.auth_organization_id,
      mfa_verified_at: request.mfa_verified_at
    }
  end

  @doc "`code` grouped for reading, such as `BCDF-GHJK`."
  def format(code), do: String.slice(code, 0, 4) <> "-" <> String.slice(code, 4, 4)

  @doc "A confirmation code grouped for reading, such as `BCD-FGH`."
  def format_confirmation(code), do: String.slice(code, 0, 3) <> "-" <> String.slice(code, 3, 3)

  def ttl_seconds, do: @ttl_seconds
  def max_confirmation_attempts, do: @max_confirmation_attempts

  defp pending(code, fingerprint) do
    with code when is_binary(code) <- normalize(code, @code_length) do
      now = Tuist.Time.utc_now()

      query =
        from(request in __MODULE__, where: request.code_hash == ^hash(code) and request.expires_at > ^now)

      query = if fingerprint, do: where(query, [r], r.fingerprint == ^fingerprint), else: query
      Repo.one(query)
    end
  end

  defp normalize(code, length) when is_binary(code) do
    code = code |> String.upcase() |> String.replace(["-", " "], "")
    if byte_size(code) == length, do: code
  end

  defp normalize(_, _), do: nil

  defp parse(public_key) when is_binary(public_key) and byte_size(public_key) <= 16_384, do: UserSSHKey.parse(public_key)
  defp parse(_), do: {:error, :invalid_public_key}

  defp generate_code(length) do
    for <<byte <- :crypto.strong_rand_bytes(length)>>, into: "" do
      # 256 is not a multiple of 20; the slight bias is negligible here.
      <<Enum.at(@alphabet, rem(byte, length(@alphabet)))>>
    end
  end

  defp hash(code), do: :crypto.hash(:sha256, code)
end
