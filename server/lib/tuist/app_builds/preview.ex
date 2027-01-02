defmodule Tuist.AppBuilds.Preview do
  @moduledoc """
  A module that represents a preview.
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias Tuist.Projects.Project

  @derive {
    Flop.Schema,
    filterable: [
      :project_id,
      :display_name,
      :git_branch,
      :git_commit_sha,
      :bundle_identifier,
      :track
    ],
    sortable: [:inserted_at, :bundle_identifier]
  }

  @primary_key {:id, UUIDv7, autogenerate: true}
  schema "previews" do
    # Only builds whose upload completed: one `tuist share` started and never
    # finished has no archive to download or install.
    # When `Tuist.Push.notify_new_preview/1` queued the preview's
    # notification, so a preview with several builds notifies once.
    field :new_preview_notified_at, :utc_datetime

    has_many :app_builds, Tuist.AppBuilds.AppBuild, where: [upload_completed: true]
    belongs_to :project, Project
    belongs_to :created_by_account, Tuist.Accounts.Account
    field :created_by_user_id, :integer
    field :created_from_ci, :boolean
    field :display_name, :string
    field :bundle_identifier, :string
    field :version, :string
    field :git_branch, :string
    field :git_commit_sha, :string
    field :git_ref, :string
    field :track, :string, default: ""
    field :release_notes, :string

    field :supported_platforms, {:array, Ecto.Enum},
      values: [
        ios: 0,
        ios_simulator: 1,
        tvos: 2,
        tvos_simulator: 3,
        watchos: 4,
        watchos_simulator: 5,
        visionos: 6,
        visionos_simulator: 7,
        macos: 8,
        android: 9,
        linux: 10
      ]

    field :visibility, Ecto.Enum,
      values: [
        public: 0,
        private: 1
      ]

    timestamps(type: :utc_datetime)
  end

  def author_account(preview), do: Tuist.Accounts.author_account(preview.created_by_account, preview.created_by_user_id)

  def created_from_ci?(%__MODULE__{created_from_ci: nil, created_by_user_id: id}) when is_integer(id), do: false

  def created_from_ci?(%__MODULE__{created_from_ci: nil, created_by_account: account}),
    do: is_nil(account) or is_nil(account.user_id)

  def created_from_ci?(%__MODULE__{created_from_ci: ci}), do: ci

  def create_changeset(token, attrs) do
    token
    |> cast(attrs, [
      :project_id,
      :display_name,
      :bundle_identifier,
      :version,
      :inserted_at,
      :git_branch,
      :git_commit_sha,
      :git_ref,
      :created_by_account_id,
      :created_by_user_id,
      :created_from_ci,
      :supported_platforms,
      :visibility,
      :track,
      :release_notes
    ])
    |> validate_length(:release_notes, max: 10_000)
    |> validate_subset(:supported_platforms, Ecto.Enum.values(__MODULE__, :supported_platforms))
    |> validate_required([:project_id])
  end

  def map_simulators_to_devices(platforms) do
    platforms
    |> Enum.map(&simulator_to_device/1)
    |> Enum.uniq()
  end

  def simulator_to_device(platform) do
    case platform do
      :ios_simulator -> :ios
      :tvos_simulator -> :tvos
      :watchos_simulator -> :watchos
      :visionos_simulator -> :visionos
      other -> other
    end
  end
end
