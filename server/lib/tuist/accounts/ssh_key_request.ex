defmodule Tuist.Accounts.SSHKeyRequest do
  @moduledoc """
  A public key `ssh tuist.run` does not know yet, waiting for a member to add
  it to their profile. The terminal shows a link with a one-time code; the
  member signs in on that page, with the SSO and two-factor sign-in their
  organizations require, and adds the key through `UserSSHKey.add/4`, which
  records that sign-in. The SSH session waits meanwhile and continues once the
  key is on the profile.

  A request lives ten minutes and only the code's hash is stored.
  """
  use Ecto.Schema

  import Ecto.Query

  alias Tuist.Accounts.UserSSHKey
  alias Tuist.Repo

  @ttl_seconds 600
  # No vowels, so a code never spells a word; 20^8 codes for ten minutes.
  @alphabet ~c"BCDFGHJKLMNPQRSTVWXZ"
  @code_length 8

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "ssh_key_requests" do
    field :code_hash, :binary
    field :public_key, :string
    field :fingerprint, :string
    field :remote_ip, :string
    field :expires_at, :utc_datetime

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

      code = generate_code()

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
  key is on a profile, `:pending` while it waits, `:expired` otherwise.
  """
  def status(code, public_key) do
    case parse(public_key) do
      {:ok, key, _line, _comment} ->
        cond do
          UserSSHKey.get_by_public_key(key) -> :added
          match?(%__MODULE__{}, pending(code, UserSSHKey.fingerprint(key))) -> :pending
          true -> :expired
        end

      _ ->
        :expired
    end
  end

  @doc "The unexpired request `code` names, or nil."
  def get(code), do: pending(code, nil)

  @doc """
  Adds the request's key to `user` with the sign-in of `session`, under
  `name`, and ends the request. The errors are `UserSSHKey.add/4`'s, and
  `:not_found` for an unknown or expired request.
  """
  def approve(code, user, session, name \\ nil) do
    case get(code) do
      %__MODULE__{} = request ->
        with {:ok, key} <- UserSSHKey.add(user, session, request.public_key, name) do
          Repo.delete_all(from(r in __MODULE__, where: r.id == ^request.id))
          {:ok, key}
        end

      _ ->
        {:error, :not_found}
    end
  end

  @doc "`code` grouped for reading, such as `BCDF-GHJK`."
  def format(code), do: String.slice(code, 0, 4) <> "-" <> String.slice(code, 4, 4)

  def ttl_seconds, do: @ttl_seconds

  defp pending(code, fingerprint) do
    with code when is_binary(code) <- normalize(code) do
      now = Tuist.Time.utc_now()

      query =
        from(request in __MODULE__, where: request.code_hash == ^hash(code) and request.expires_at > ^now)

      query = if fingerprint, do: where(query, [r], r.fingerprint == ^fingerprint), else: query
      Repo.one(query)
    end
  end

  defp normalize(code) when is_binary(code) do
    code = code |> String.upcase() |> String.replace(["-", " "], "")
    if byte_size(code) == @code_length, do: code
  end

  defp normalize(_), do: nil

  defp parse(public_key) when is_binary(public_key) and byte_size(public_key) <= 16_384, do: UserSSHKey.parse(public_key)
  defp parse(_), do: {:error, :invalid_public_key}

  defp generate_code do
    for <<byte <- :crypto.strong_rand_bytes(@code_length)>>, into: "" do
      # 256 is not a multiple of 20; the slight bias is negligible here.
      <<Enum.at(@alphabet, rem(byte, length(@alphabet)))>>
    end
  end

  defp hash(code), do: :crypto.hash(:sha256, code)
end
