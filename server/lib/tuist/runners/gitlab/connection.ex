defmodule Tuist.Runners.GitLab.Connection do
  @moduledoc """
  An encrypted GitLab runner credential bound to an account and GitLab instance.

  Tuist rotates the runner authentication token itself
  (`Tuist.Runners.GitLab.rotate_runner_token/1`): the token a customer pastes is
  replaced on the first poll, and its successors before GitLab's expiry or
  after `GitLab.runner_token_max_age/0`, whichever comes first.
  `runner_token_rotated_at` is nil until Tuist has rotated the current token.
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias Tuist.Accounts.Account
  alias Tuist.Vault.Binary

  schema "runner_gitlab_connections" do
    field :url, :string, default: "https://gitlab.com"
    field :runner_token, Binary, redact: true
    field :runner_token_rotated_at, :utc_datetime
    field :runner_token_expires_at, :utc_datetime
    field :enabled, :boolean, default: true
    field :last_polled_at, :utc_datetime
    field :last_error, :string
    belongs_to :account, Account
    timestamps(type: :utc_datetime)
  end

  def changeset(connection, attrs) do
    connection
    |> cast(attrs, [:account_id, :url, :runner_token, :enabled])
    |> validate_required([:account_id, :url, :runner_token])
    |> update_change(:url, &String.trim_trailing(&1, "/"))
    |> validate_change(:url, fn :url, url ->
      case URI.parse(url) do
        %URI{scheme: "https", host: host, userinfo: nil, query: nil, fragment: nil} when is_binary(host) and host != "" ->
          []

        _ ->
          [url: "must be an HTTPS GitLab instance URL without credentials, query or fragment"]
      end
    end)
    |> clear_rotation_on_new_token()
    |> validate_format(:runner_token, ~r/\Aglrt-/, message: "must be a runner authentication token (starts with glrt-)")
    |> unique_constraint([:account_id, :url])
  end

  # A pasted token is rotated on the next poll, so no copy a person saw stays valid.
  defp clear_rotation_on_new_token(changeset) do
    if get_change(changeset, :runner_token) do
      # The poller may have set these since this connection was read.
      changeset
      |> force_change(:runner_token_rotated_at, nil)
      |> force_change(:runner_token_expires_at, nil)
    else
      changeset
    end
  end
end
