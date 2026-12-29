defmodule Tuist.Runners.CacheVolumes.Volume do
  @moduledoc false
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "runner_cache_volumes" do
    belongs_to(:account, Tuist.Accounts.Account)
    field(:repository_id, :integer)
    field(:provider, :string, default: "github")
    field(:provider_instance, :string, default: "github.com")
    field(:scope_id, :string)
    field(:repository, :string)
    field(:default_branch, :string)
    # An `api` checkout volume's clone URL; GitHub volumes clone from `repository`.
    field(:clone_url, :string)
    field(:key, :string)
    field(:platform, :string, default: "linux")
    # `asif` for a macOS volume the host hot-plugs as a USB disk, `host` for a
    # Linux volume the host kernel mounts, `sparse` otherwise.
    field(:format, :string, default: "sparse")
    field(:architecture, :string)
    field(:uid, :integer)
    field(:generation, :integer, default: 1)
    field(:head_id, :binary_id)
    field(:requested_volume_bytes, :integer)
    field(:paths, {:array, :string})
    field(:last_used_at, :utc_datetime_usec)
    field(:deleted_at, :utc_datetime_usec)
    timestamps(type: :utc_datetime)
  end
end
