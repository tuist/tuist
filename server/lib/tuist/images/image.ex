defmodule Tuist.Images.Image do
  @moduledoc """
  An account-owned OCI image: a public source, or a Dockerfile Tuist builds
  into its account image registry (`Tuist.Images.Builds`), which then becomes
  its source. Registration alone does not make it runnable.
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias Tuist.Accounts.Account

  @primary_key {:id, UUIDv7, autogenerate: true}
  @dockerfile_max_bytes 64 * 1024
  @component "[a-z0-9]+(?:(?:[._]|__|-+)[a-z0-9]+)*"
  @source_format Regex.compile!("\\A(?:docker\\.io|ghcr\\.io)/#{@component}(?:/#{@component})+@sha256:[0-9a-f]{64}\\z")

  schema "account_images" do
    field :name, :string
    # Nil only while an image with a Dockerfile has not been built yet.
    field :source, :string
    field :dockerfile, :string
    # The tag `source` was resolved from (`Tuist.Images.Reference`), or nil
    # when it was registered by digest.
    field :source_ref, :string
    field :target_platform, :string, default: "linux/amd64"
    field :state, :string, default: "registered"
    field :build_id, Ecto.UUID
    field :build_requested_at, :utc_datetime
    field :build_error, :string
    field :build_message, :string
    field :artifact, :map
    # Set on an update's candidate: the image whose source it replaces once it
    # converts (`Tuist.Images.update_source/3`). Candidates are not images of
    # their own; every account-facing lookup leaves them out.
    field :replaces_id, UUIDv7
    belongs_to :account, Account

    timestamps(type: :utc_datetime)
  end

  def changeset(image, attrs) do
    image
    |> cast(attrs, [:name, :source, :source_ref, :dockerfile, :target_platform])
    |> validate_required([:name, :target_platform])
    |> validate_source_or_dockerfile()
    |> validate_length(:name, max: 32)
    |> validate_format(:name, ~r/\A[a-z][a-z0-9]*(?:-[a-z0-9]+)*\z/,
      message: "must start with a letter and contain lowercase letters, digits, and single separating hyphens"
    )
    |> validate_length(:source, max: 512)
    |> validate_length(:source_ref, max: 512)
    |> validate_format(:source, @source_format,
      message:
        "must be a docker.io or ghcr.io image by tag, such as docker.io/library/ubuntu:24.04, or pinned with @sha256 and 64 lowercase hex digits; URLs and credentials are not accepted"
    )
    |> validate_length(:dockerfile, max: @dockerfile_max_bytes, count: :bytes)
    |> validate_inclusion(:target_platform, ["linux/amd64"])
    |> unique_constraint(:name, name: :account_images_account_id_name_current_index)
    |> unique_constraint(:replaces_id, name: :account_images_replaces_id_index)
    |> foreign_key_constraint(:account_id)
  end

  def dockerfile_max_bytes, do: @dockerfile_max_bytes

  defp validate_source_or_dockerfile(changeset) do
    case {get_field(changeset, :source), get_field(changeset, :dockerfile)} do
      {nil, nil} ->
        add_error(changeset, :source, "can't be blank without a Dockerfile")

      {source, dockerfile} when is_binary(source) and is_binary(dockerfile) ->
        add_error(changeset, :dockerfile, "can't be combined with a source")

      _ ->
        changeset
    end
  end
end
