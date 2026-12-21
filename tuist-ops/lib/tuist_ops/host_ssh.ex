defmodule TuistOps.HostSSH do
  @moduledoc """
  Approved SSH access for Amp orbs to Tuist's macOS and OVH Linux hosts.

  An agent calls Atlas' `request_host_ssh` MCP tool with a throwaway
  Ed25519 public key; once the person it works for approves that exact
  call in Atlas, Atlas calls `issue_atlas_approved/1` (through
  `POST /api/v1/atlas/ssh-certificates`) as that person. tuist-ops then
  records a `TuistOps.HostSSH.Grant` and signs the key with the host
  SSH CA into a certificate that:

    * names one principal for the grant's tier: `diag@<machine>`
      (the default), which only that host's read-only `tuist-diag` user
      accepts (`/etc/ssh/tuist-principals/tuist-diag`), or
      `ops@<machine>` (`operator`), for the VM experiments a macOS
      host's `tuist-ops-diag` user runs through `tuist-diag-vm`. A host
      that has no user for a principal refuses the certificate;
    * carries a KeyID naming the approver, thread and approval, which
      the host's sshd logs on login;
    * only works from where the kube-impersonator's tunnel arrives:
      the tailnet for a macOS host, and the cluster's pod network for an
      OVH Linux host, which the tunnel dials from the Pomerium pod
      (`source-address 100.64.0.0/10,192.168.0.0/16`; every env's pod
      subnet is 192.168.0.0/16). A macOS host's pf drops :22 from its
      VMs' 192.168.64.0/24, so the pod range adds no path to it;
    * permits a pty and nothing else: no port, agent or X11 forwarding;
    * expires with the grant, after at most an hour.

  The orb reaches the host only through the kube-impersonator's
  `/orb-ssh/<machine>` tunnel, which checks `active_grant/4` and closes
  at the grant's expiry. Every env needs approval, staging included.
  """

  import Ecto.Query, only: [from: 2]

  alias TuistOps.HostSSH.Certificate
  alias TuistOps.HostSSH.Grant
  alias TuistOps.JIT.Policy
  alias TuistOps.Repo

  @max_ttl_seconds 60 * 60
  # The certificate starts a minute early so a host clock slightly
  # behind ours still accepts it.
  @clock_skew_seconds 60
  @principal_prefixes %{"diag" => "diag@", "operator" => "ops@"}
  @source_address "100.64.0.0/10,192.168.0.0/16"
  @extensions ["permit-pty"]

  @doc """
  Issues a certificate a person approved in Atlas. `attrs` (string keys):
  `email` (the approver, who must hold an engineering tailnet role),
  `env`, `machine`, `thread_id`, `intent`, `ttl_seconds` (1..3600),
  `public_key` (`ssh-ed25519 …`), `approval_id` and, optionally, `tier`
  (`diag`, the default, or `operator`). One approval issues at most once.

  Returns `{:ok, %{grant: grant, certificate: line, principal: p}}`.
  """
  def issue_atlas_approved(attrs) when is_map(attrs) do
    now = DateTime.truncate(DateTime.utc_now(), :second)

    with {:ok, ca} <- Certificate.load_ca(TuistOps.Environment.host_ssh_ca_key()),
         {:ok, ttl} <- ttl(attrs["ttl_seconds"]),
         {:ok, tier, prefix} <- tier(attrs["tier"]),
         {:ok, public_key} <- Certificate.parse_public_key(attrs["public_key"]),
         :ok <- authorize(attrs["email"], attrs["env"]) do
      expires_at = DateTime.add(now, ttl, :second)

      serial =
        :crypto.strong_rand_bytes(8)
        |> :binary.decode_unsigned()
        |> Bitwise.band(0x7FFFFFFFFFFFFFFF)

      principal = prefix <> to_string(attrs["machine"])

      key_id =
        "approver=#{attrs["email"]} thread=#{attrs["thread_id"]} approval=#{attrs["approval_id"]} " <>
          "env=#{attrs["env"]} machine=#{attrs["machine"]} tier=#{tier}"

      changeset =
        Grant.create_changeset(%{
          approver_email: attrs["email"],
          orb_thread_id: attrs["thread_id"],
          env: attrs["env"],
          machine: attrs["machine"],
          tier: tier,
          intent: attrs["intent"],
          atlas_approval_id: attrs["approval_id"] && to_string(attrs["approval_id"]),
          public_key_fingerprint: Certificate.fingerprint(public_key),
          serial: serial,
          key_id: key_id,
          expires_at: expires_at
        })

      # Validate before signing, so nothing is signed for a grant that
      # is never recorded.
      with {:ok, grant} <- insert(changeset) do
        certificate =
          Certificate.sign(ca, public_key,
            serial: serial,
            key_id: key_id,
            principals: [principal],
            valid_after: DateTime.add(now, -@clock_skew_seconds, :second),
            valid_before: expires_at,
            critical_options: %{"source-address" => @source_address},
            extensions: @extensions
          )

        {:ok, %{grant: grant, certificate: certificate, principal: principal}}
      end
    end
  end

  @doc """
  The unexpired grant that lets `thread_id` open a tunnel to `machine`
  in `env`, or nil. `email` is the thread's creator, from the orb's
  verified token: a grant only counts when that person approved it, so
  naming someone else's thread grants nothing.
  """
  def active_grant(email, thread_id, env, machine) do
    now = DateTime.utc_now()

    Repo.one(
      from(g in Grant,
        where:
          g.approver_email == ^email and g.orb_thread_id == ^thread_id and g.env == ^env and
            g.machine == ^machine and g.expires_at > ^now,
        order_by: [desc: g.expires_at],
        limit: 1
      )
    )
  end

  defp insert(changeset) do
    case Repo.insert(changeset) do
      {:ok, grant} ->
        {:ok, grant}

      {:error, %Ecto.Changeset{errors: errors} = changeset} ->
        if match?({_, [constraint: :unique] ++ _}, errors[:atlas_approval_id]),
          do: {:error, :approval_already_used},
          else: {:error, changeset}
    end
  end

  defp ttl(ttl) when is_integer(ttl) and ttl > 0 and ttl <= @max_ttl_seconds, do: {:ok, ttl}
  defp ttl(_), do: {:error, :invalid_ttl}

  # Atlas versions without a tier argument send none: those are diag.
  defp tier(nil), do: tier("diag")

  defp tier(tier) do
    case Map.fetch(@principal_prefixes, tier) do
      {:ok, prefix} -> {:ok, tier, prefix}
      :error -> {:error, :invalid_tier}
    end
  end

  # Same role gate as an Atlas-approved cluster elevation, for every
  # env: SSH to a host is not part of anyone's standing access.
  defp authorize(email, env) when env in ["staging", "canary", "production"] do
    if Policy.self_approval_allowed?(email, "group:tuist-#{env}-write"),
      do: :ok,
      else: {:error, :not_authorized}
  end

  defp authorize(_email, _env), do: {:error, :invalid_env}

  def max_ttl_seconds, do: @max_ttl_seconds
end
