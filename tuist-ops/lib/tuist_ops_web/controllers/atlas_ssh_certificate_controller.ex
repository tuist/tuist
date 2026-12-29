defmodule TuistOpsWeb.AtlasSSHCertificateController do
  @moduledoc """
  `POST /api/v1/atlas/ssh-certificates`: signs an orb's throwaway key
  for one macOS host after the person it works for approved that exact
  call in Atlas (`request_host_ssh`). See `TuistOps.HostSSH`.

  Atlas authenticates with its projected ServiceAccount token
  (`TuistOpsWeb.Plugs.AtlasIdentityPlug`); this endpoint trusts Atlas
  for the approver's email and the approval, and still requires an
  engineering tailnet role for that email. The certificate only opens a
  tunnel for the thread its approver created.

  Body: `email`, `env` (`staging` | `canary` | `production`), `machine`,
  `thread_id`, `intent`, `ttl_seconds`, `public_key`, `approval_id`, and
  optionally `tier` (`diag`, the default, or `operator`).
  """
  use TuistOpsWeb, :controller

  alias TuistOps.HostSSH

  require Logger

  def create(conn, params) do
    case HostSSH.issue_atlas_approved(params) do
      {:ok, %{grant: grant, certificate: certificate, principal: principal}} ->
        Logger.info(
          "host_ssh: issued grant=#{grant.id} serial=#{grant.serial} approver=#{grant.approver_email} " <>
            "thread=#{grant.orb_thread_id} env=#{grant.env} machine=#{grant.machine} tier=#{grant.tier} " <>
            "key=#{grant.public_key_fingerprint} expires_at=#{DateTime.to_iso8601(grant.expires_at)}"
        )

        conn
        |> put_status(:created)
        |> json(%{
          grant_id: grant.id,
          env: grant.env,
          machine: grant.machine,
          tier: grant.tier,
          thread_id: grant.orb_thread_id,
          principal: principal,
          key_id: grant.key_id,
          serial: grant.serial,
          certificate: certificate,
          expires_at: grant.expires_at
        })

      {:error, :not_configured} ->
        error(conn, :service_unavailable, "the host SSH CA is not configured")

      {:error, :invalid_ca_key} ->
        error(
          conn,
          :service_unavailable,
          "the host SSH CA key is not an unencrypted Ed25519 OpenSSH key"
        )

      {:error, :invalid_ttl} ->
        error(
          conn,
          :unprocessable_entity,
          "ttl_seconds must be between 1 and #{HostSSH.max_ttl_seconds()}"
        )

      {:error, :invalid_tier} ->
        error(conn, :unprocessable_entity, "tier must be diag or operator")

      {:error, :invalid_public_key} ->
        error(conn, :unprocessable_entity, "public_key must be one ssh-ed25519 public key")

      {:error, :invalid_env} ->
        error(conn, :unprocessable_entity, "env must be staging, canary or production")

      {:error, :not_authorized} ->
        error(conn, :forbidden, "#{params["email"]} has no engineering tailnet role")

      {:error, :approval_already_used} ->
        error(conn, :conflict, "this Atlas approval already issued a certificate")

      {:error, %Ecto.Changeset{} = changeset} ->
        message =
          Enum.map_join(changeset.errors, "; ", fn {field, {msg, _}} -> "#{field} #{msg}" end)

        error(conn, :unprocessable_entity, message)
    end
  end

  defp error(conn, status, message) do
    conn |> put_status(status) |> json(%{error: message})
  end
end
