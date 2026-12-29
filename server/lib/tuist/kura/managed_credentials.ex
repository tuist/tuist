defmodule Tuist.Kura.ManagedCredentials do
  @moduledoc """
  Tenant-bound control-plane credentials for Tuist-managed Kura pods.

  Every managed pod used to authenticate with the one deployment-wide
  control-plane credential, which the Kura endpoints accept for whatever
  tenant a request names. One compromised pod could then register an
  endpoint, report usage, read the mesh view and introspect tokens for any
  account.

  A managed pod's credential is instead derived from that deployment secret
  and its permanent Kura tenant: client ID `managed_<tenant>`, secret
  `base64url(HMAC-SHA256(deployment secret, "tuist.kura.managed-credential.v1:<tenant>"))`
  without padding.
  The kura-controller computes the same value from `kura-shared-secrets`
  (`infra/kura-controller/controllers/managed_credential.go`), so the two must
  change together. The server recomputes it on each request, so nothing is
  stored, and the credential authenticates as the tenant's account only.
  """
  alias Tuist.Accounts.Account
  alias Tuist.Environment
  alias Tuist.Kura.Identity

  @prefix "managed_"
  @context "tuist.kura.managed-credential.v1:"

  def client_id(tenant) when is_binary(tenant), do: @prefix <> tenant

  def managed_client_id?(client_id) when is_binary(client_id), do: String.starts_with?(client_id, @prefix)
  def managed_client_id?(_client_id), do: false

  def secret(tenant) when is_binary(tenant) do
    :hmac
    |> :crypto.mac(:sha256, Environment.kura_control_plane_client_secret(), @context <> tenant)
    |> Base.url_encode64(padding: false)
  end

  @doc """
  Returns `{:ok, account}` for a managed pod's credential, the account whose
  permanent Kura tenant it was derived for, or `:error`.
  """
  def verify(@prefix <> tenant, presented) when tenant != "" and is_binary(presented) do
    with true <- Environment.kura_control_plane_configured?(),
         true <- Plug.Crypto.secure_compare(secret(tenant), presented),
         %Account{} = account <- Identity.account(tenant) do
      {:ok, account}
    else
      _ -> :error
    end
  end

  def verify(_client_id, _presented), do: :error
end
