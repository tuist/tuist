defmodule TuistOps.HostSSH.Grant do
  @moduledoc """
  One SSH certificate issued to an Amp orb thread for one macOS host,
  after the person it acts for approved that exact call in Atlas
  (`request_host_ssh`). The row is both the audit record and what the
  kube-impersonator's `/orb-ssh/<machine>` tunnel checks: a tunnel opens
  only while a grant for that env, machine and thread, approved by the
  thread's creator, has not expired.
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias TuistOps.JIT.Request

  @envs ~w(staging canary production)
  @tiers ~w(diag operator)
  # A Kubernetes object name that is also a DNS label: the Machine, its
  # Node and its tailnet egress Service share it.
  @machine_format ~r/^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$/

  schema "host_ssh_grants" do
    field :approver_email, :string
    field :orb_thread_id, :string
    field :env, :string
    field :machine, :string
    field :tier, :string, default: "diag"
    field :intent, :string
    field :atlas_approval_id, :string
    field :public_key_fingerprint, :string
    field :serial, :integer
    field :key_id, :string
    field :expires_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end

  def create_changeset(attrs) do
    %__MODULE__{}
    |> cast(attrs, [
      :approver_email,
      :orb_thread_id,
      :env,
      :machine,
      :tier,
      :intent,
      :atlas_approval_id,
      :public_key_fingerprint,
      :serial,
      :key_id,
      :expires_at
    ])
    |> validate_required([
      :tier,
      :approver_email,
      :orb_thread_id,
      :env,
      :machine,
      :intent,
      :atlas_approval_id,
      :public_key_fingerprint,
      :serial,
      :key_id,
      :expires_at
    ])
    |> validate_inclusion(:env, @envs)
    |> validate_inclusion(:tier, @tiers)
    |> validate_format(:machine, @machine_format)
    |> validate_length(:intent, min: 5, max: 500)
    |> validate_change(:orb_thread_id, fn :orb_thread_id, id ->
      if Request.orb_thread_id?(id), do: [], else: [orb_thread_id: "is not an Amp thread ID"]
    end)
    |> unique_constraint(:atlas_approval_id)
  end

  def envs, do: @envs
  def tiers, do: @tiers
end
