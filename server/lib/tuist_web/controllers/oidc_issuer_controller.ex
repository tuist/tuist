defmodule TuistWeb.OIDCIssuerController do
  @moduledoc """
  The per-account OpenID Connect issuer that Anthropic Workload Identity
  Federation (`Tuist.Sandboxes.Anthropic.Federation`) and Bitrise OIDC trust
  policies (`Tuist.Runners.Bitrise.Federation`) verify Tuist-signed tokens
  against.
  """
  use TuistWeb, :controller

  alias Tuist.Accounts
  alias Tuist.Accounts.ClaudeLinkedBilling
  alias Tuist.Runners.Bitrise.Federation, as: BitriseFederation
  alias Tuist.Sandboxes.Anthropic.Federation

  def openid_configuration(conn, %{"account_id" => account_id}) do
    with_account(conn, account_id, fn conn, id -> json(conn, Federation.openid_configuration(id)) end)
  end

  def jwks(conn, %{"account_id" => account_id}) do
    with_account(conn, account_id, fn conn, _id -> json(conn, jwks()) end)
  end

  defp jwks do
    %{"keys" => Federation.jwks()["keys"] ++ BitriseFederation.public_keys()}
  end

  @doc "Tuist's own issuer for its Claude Platform linked billing app (`ClaudeLinkedBilling`)."
  def claude_linked_billing_openid_configuration(conn, _params) do
    conn |> put_resp_header("cache-control", "public, max-age=300") |> json(ClaudeLinkedBilling.openid_configuration())
  end

  def claude_linked_billing_jwks(conn, _params) do
    conn |> put_resp_header("cache-control", "public, max-age=300") |> json(ClaudeLinkedBilling.jwks())
  end

  defp with_account(conn, account_id, fun) do
    with {id, ""} <- Integer.parse(account_id),
         {:ok, _account} <- Accounts.get_account_by_id(id) do
      conn |> put_resp_header("cache-control", "public, max-age=300") |> fun.(id)
    else
      _ -> conn |> put_status(:not_found) |> json(%{message: "Issuer not found."})
    end
  end
end
