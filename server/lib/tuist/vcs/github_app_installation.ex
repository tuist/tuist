defmodule Tuist.VCS.GitHubAppInstallation do
  @moduledoc """
  A `GitHubAppInstallation` represents an account's connection to a GitHub
  App installation. For github.com (the default `client_url`), the App's
  credentials live in environment variables and the installation row only
  carries the `installation_id` GitHub assigned at install time. For
  GitHub Enterprise Server (a custom `client_url`), the row also stores
  per-installation App credentials (`app_id`, `client_id`, `private_key`,
  `webhook_secret`) registered through GitHub's App manifest flow. The App's
  OAuth `client_secret` is not kept: Tuist only authenticates as the App.

  An organization rotates the private key and webhook secret from the
  integrations page (`Tuist.VCS.rotate_github_app_private_key/2` and
  `Tuist.VCS.rotate_github_app_webhook_secret/1`). After a webhook secret
  rotation the replaced secret stays in `previous_webhook_secret` and is
  accepted until `previous_webhook_secret_expires_at`. An optional `api_url` routes server-side requests through a
  public proxy while `client_url` remains the browser URL and instance identity.

  `installation_id` is `nil` while a manifest-flow registration is pending
  (the customer has registered the App on their GHES instance but has not
  yet installed it); the setup callback fills it in.
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias Tuist.Accounts.Account
  alias Tuist.Vault.Binary
  alias Tuist.VCS

  @default_client_url "https://github.com"

  @primary_key {:id, UUIDv7, autogenerate: true}
  @foreign_key_type UUIDv7

  schema "github_app_installations" do
    field :installation_id, :string
    field :html_url, :string
    field :client_url, :string, default: @default_client_url
    field :api_url, :string

    field :app_id, :string
    field :app_slug, :string
    field :client_id, :string
    field :client_secret, Binary
    field :private_key, Binary
    field :webhook_secret, Binary
    field :previous_webhook_secret, Binary
    field :webhook_secret_rotation_pending, :boolean, default: false
    field :previous_webhook_secret_expires_at, :utc_datetime

    belongs_to :account, Account, type: :integer

    timestamps(type: :utc_datetime)
  end

  @cast_fields [
    :account_id,
    :installation_id,
    :html_url,
    :client_url,
    :api_url,
    :app_id,
    :app_slug,
    :client_id,
    :client_secret,
    :private_key,
    :webhook_secret
  ]

  def changeset(github_app_installation \\ %__MODULE__{}, attrs) do
    github_app_installation
    |> cast(attrs, @cast_fields)
    |> normalize_client_url()
    |> normalize_api_url()
    |> validate_required([:account_id, :client_url])
    |> validate_install_state()
    |> validate_change(:client_url, fn :client_url, value ->
      case VCS.validate_client_url(value) do
        {:ok, _} -> []
        {:error, _} -> [client_url: "must be a valid URL like https://github.example.com"]
      end
    end)
    |> validate_api_override()
    |> unique_constraint([:account_id])
    |> unique_constraint([:installation_id], name: :github_app_installations_client_url_installation_id_index)
    |> unique_constraint([:app_id], name: :github_app_installations_client_url_app_id_index)
    |> foreign_key_constraint(:account_id)
  end

  defp normalize_api_url(changeset) do
    case fetch_change(changeset, :api_url) do
      {:ok, value} ->
        case VCS.validate_api_url(value) do
          {:ok, normalized} ->
            put_change(changeset, :api_url, normalized)

          {:error, _} ->
            add_error(changeset, :api_url, "must be a valid API base URL without credentials, query, or fragment")
        end

      :error ->
        changeset
    end
  end

  defp validate_api_override(changeset) do
    if get_field(changeset, :client_url) == @default_client_url and get_field(changeset, :api_url) do
      add_error(changeset, :api_url, "is only available for GitHub Enterprise Server")
    else
      changeset
    end
  end

  # A row is valid if it carries either an installation_id (post-install
  # state) or a private_key (pending manifest-flow registration). Both
  # together is also fine — that's the steady state for a GHES install.
  defp validate_install_state(changeset) do
    has_installation_id? = field_present?(changeset, :installation_id)
    has_private_key? = field_present?(changeset, :private_key)

    if has_installation_id? or has_private_key? do
      changeset
    else
      add_error(changeset, :installation_id, "can't be blank")
    end
  end

  defp field_present?(changeset, field) do
    case get_field(changeset, field) do
      nil -> false
      "" -> false
      _ -> true
    end
  end

  @doc """
  Changes the App credentials of an installation that has its own, for
  rotation. Leaves identity and install state untouched.
  """
  def credentials_changeset(%__MODULE__{} = github_app_installation, attrs) do
    github_app_installation
    |> cast(attrs, [
      :private_key,
      :webhook_secret,
      :previous_webhook_secret,
      :previous_webhook_secret_expires_at,
      :webhook_secret_rotation_pending
    ])
    |> validate_required([:private_key, :webhook_secret])
  end

  @doc """
  The webhook secrets that verify a delivery for this installation at `now`:
  the current one, plus the one a rotation replaced while its overlap lasts.
  """
  def accepted_webhook_secrets(%__MODULE__{} = installation, now \\ DateTime.utc_now()) do
    previous =
      with secret when is_binary(secret) <- installation.previous_webhook_secret,
           %DateTime{} = expires_at <- installation.previous_webhook_secret_expires_at,
           :gt <- DateTime.compare(expires_at, now) do
        [secret]
      else
        _ -> []
      end

    Enum.filter([installation.webhook_secret], &is_binary/1) ++ previous
  end

  def update_changeset(github_app_installation, attrs) do
    github_app_installation
    |> cast(attrs, [:html_url, :installation_id, :app_slug])
    |> validate_required([])
    |> unique_constraint([:installation_id])
  end

  @doc """
  Returns true if the installation lives on a GitHub Enterprise Server
  instance (any non-default `client_url`). Drives URL/link rendering and
  API base URL selection when no `api_url` override is configured.

  Independent of `per_installation_credentials?/1` — today GHES rows
  always carry per-installation credentials and github.com rows never
  do, but the two questions answer different things and may diverge if
  we ever offer per-tenant Apps on github.com.
  """
  def enterprise?(%__MODULE__{client_url: client_url}) when is_binary(client_url), do: client_url != @default_client_url

  def enterprise?(_), do: false

  @doc """
  Returns true if the installation carries its own App credentials
  (manifest-flow registered) and we should authenticate as it using
  those, rather than falling back to the global `TUIST_GITHUB_APP_*`
  env vars.
  """
  def per_installation_credentials?(%__MODULE__{app_id: app_id, private_key: pk})
      when is_binary(app_id) and is_binary(pk), do: true

  def per_installation_credentials?(_), do: false

  defp normalize_client_url(changeset) do
    case get_change(changeset, :client_url) do
      nil ->
        changeset

      "" ->
        put_change(changeset, :client_url, @default_client_url)

      url when is_binary(url) ->
        put_change(changeset, :client_url, url |> String.trim() |> String.trim_trailing("/"))

      _ ->
        changeset
    end
  end
end
