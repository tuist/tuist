defmodule Tuist.Accounts.UserGitHubConnection do
  @moduledoc """
  The github.com account a user proved they control, read by
  `Tuist.VCS.RepositoryBroker` to check the user's own repository permission.

  This is not a sign-in credential: nothing signs in through it, so one GitHub
  account may be connected to several Tuist users (OpenID Connect's issuer and
  subject identify the GitHub user, never an email). Sign-in identities stay in
  `oauth2_identities`, where a GitHub account belongs to one user.

  A connection is made only through an attempt the app the user is signed in
  to starts with the user's own token (`start_attempt/2`): the user it binds to
  comes from that token. The browser that authorizes GitHub must be signed in
  to Tuist as that same user (`TuistWeb.GitHubConnectController`), and ends
  with a short-lived code (`issue_code/2`) that only the starter's PKCE
  verifier redeems (`redeem/3`), so a connect link sent to someone else cannot
  bind their GitHub account to the sender. No GitHub token is stored.
  """
  use Ecto.Schema

  import Ecto.Changeset
  import Ecto.Query

  alias Tuist.Accounts
  alias Tuist.Accounts.User
  alias Tuist.Accounts.Workers.SecurityNotificationWorker
  alias Tuist.Repo

  @attempt_salt "github_connection_attempt"
  @code_salt "github_connection_code"
  @attempt_max_age 600
  # The app redeems the code as soon as the browser returns. A code is not
  # single-use within this window, but only the user who started the attempt,
  # holding its verifier, can redeem it.
  @code_max_age 60
  @loopback ~r/\Ahttp:\/\/127\.0\.0\.1:\d{1,5}\/callback\z/

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "user_github_connections" do
    belongs_to :user, User
    field :github_id, :string
    field :github_login, :string

    timestamps(type: :utc_datetime)
  end

  def get(%User{id: user_id}), do: Repo.get_by(__MODULE__, user_id: user_id)

  @doc """
  Starts a connection for `user`, who is the holder of the token the request
  came with. `redirect_uri` is one of the Luft native callbacks and
  `code_challenge` an S256 PKCE challenge; `state` is returned with the code.
  Returns a signed attempt for the browser to open.
  """
  def start_attempt(%User{id: user_id}, %{"code_challenge" => challenge, "redirect_uri" => redirect_uri} = params) do
    state = params["state"]

    if is_binary(challenge) and byte_size(challenge) == 43 and redirect_uri?(redirect_uri) and
         (is_nil(state) or (is_binary(state) and byte_size(state) in 1..512)) do
      {:ok, sign(@attempt_salt, %{user_id: user_id, challenge: challenge, redirect_uri: redirect_uri, state: state})}
    else
      {:error, :invalid_request}
    end
  end

  def start_attempt(_user, _params), do: {:error, :invalid_request}

  @doc "The attempt `token` stands for, with the user it connects, while it is fresh."
  def verify_attempt(token) when is_binary(token) do
    with {:ok, %{user_id: user_id} = attempt} <- verify(@attempt_salt, token, @attempt_max_age),
         %User{active: true, disabled_at: nil} = user <- Accounts.get_user_by_id(user_id) do
      {:ok, Map.put(attempt, :user, user)}
    else
      _ -> {:error, :invalid_attempt}
    end
  end

  def verify_attempt(_token), do: {:error, :invalid_attempt}

  @doc "The URL the browser returns to with a 60-second code for `github`."
  def issue_code(attempt, %{id: github_id, login: login}) do
    code =
      sign(@code_salt, %{
        user_id: attempt.user_id,
        challenge: attempt.challenge,
        github_id: github_id,
        github_login: login
      })

    query = URI.encode_query(Enum.reject([code: code, state: attempt.state], &is_nil(elem(&1, 1))))
    attempt.redirect_uri <> "?" <> query
  end

  @doc """
  Saves the connection a short-lived `code` carries for `user`, the holder of the
  request's token, given the verifier of the challenge the attempt started
  with. Redeeming the same code again saves the same connection.
  """
  def redeem(%User{id: user_id} = user, code, verifier) when is_binary(code) and is_binary(verifier) do
    with {:ok, %{user_id: ^user_id, challenge: challenge} = claims} <- verify(@code_salt, code, @code_max_age),
         true <- Plug.Crypto.secure_compare(challenge(verifier), challenge) do
      connect(user, %{id: claims.github_id, login: claims.github_login})
    else
      _ -> {:error, :invalid_code}
    end
  end

  def redeem(_user, _code, _verifier), do: {:error, :invalid_code}

  @doc """
  Connects `github` to `user`, replacing the account connected before. The
  user's credentials must still stand (`Accounts.issue_user_credential/2`),
  and a change sends a security email.
  """
  def connect(%User{} = user, %{id: github_id, login: login}) do
    Accounts.issue_user_credential(user, fn ->
      case get(user) do
        %__MODULE__{github_id: ^github_id} = connection ->
          connection |> changeset(%{github_login: login}) |> Repo.update()

        existing ->
          if existing, do: Repo.delete!(existing)

          with {:ok, connection} <-
                 %__MODULE__{user_id: user.id}
                 |> changeset(%{github_id: github_id, github_login: login})
                 |> Repo.insert() do
            SecurityNotificationWorker.enqueue(user, :github_connected)
            {:ok, connection}
          end
      end
    end)
  end

  def disconnect(%User{id: user_id} = user) do
    case Repo.delete_all(from(c in __MODULE__, where: c.user_id == ^user_id)) do
      {0, _} ->
        :ok

      _ ->
        SecurityNotificationWorker.enqueue(user, :github_disconnected)
        :ok
    end
  end

  defp changeset(connection, attrs) do
    connection
    |> cast(attrs, [:github_id, :github_login])
    |> validate_required([:github_id, :github_login])
    |> unique_constraint(:user_id)
  end

  defp redirect_uri?("luft://oauth-callback"), do: true
  defp redirect_uri?(uri) when is_binary(uri), do: Regex.match?(@loopback, uri)
  defp redirect_uri?(_uri), do: false

  defp challenge(verifier), do: Base.url_encode64(:crypto.hash(:sha256, verifier), padding: false)

  defp sign(salt, payload), do: Phoenix.Token.sign(Tuist.Web.endpoint(), salt, payload)

  defp verify(salt, token, max_age), do: Phoenix.Token.verify(Tuist.Web.endpoint(), salt, token, max_age: max_age)
end
