defmodule Tuist.Images do
  @moduledoc """
  Account image source registrations shared by runners and sandboxes.

  Sources are immutable and digest-pinned. Registration validates the reference,
  not its availability, anonymous pull access, architecture or guest contract.
  Nothing fetches or executes an image here. A converted image can be selected
  as a Linux sandbox's template (`sandbox_template/1`), and a Linux runner
  profile can run one that converted (`runner_image/2`).
  Callers authorize the account before entering this context; every lookup and deletion also scopes by that account.
  """

  import Ecto.Query

  alias Ecto.Changeset
  alias Tuist.Accounts.Account
  alias Tuist.Images.Image
  alias Tuist.Repo
  alias Tuist.Runners.Profile
  alias Tuist.Sandboxes.AgentEnvironment

  @max_per_account 20

  # A converted image runs as sandbox template `img-<artifact sha256>`, which
  # sandboxd installs under no other name, so a template holds the same bytes
  # on every node whichever account installed it first.
  @sandbox_template_prefix "img-"
  # Grown sparse on the node, like the `ci` template's rootfs. The builder
  # caps an image's content at 8 GiB.
  @sandbox_rootfs_bytes 16 * 1024 * 1024 * 1024

  def max_per_account, do: @max_per_account

  def sandbox_rootfs_bytes, do: @sandbox_rootfs_bytes

  @doc "Whether `template` names a converted account image."
  def sandbox_template?(template) when is_binary(template), do: String.starts_with?(template, @sandbox_template_prefix)
  def sandbox_template?(_template), do: false

  @doc "The sandbox template a converted image runs as; `nil` before it converted or once it expired."
  def sandbox_template(%Image{state: "converted", artifact: %{"sha256" => sha256}}) when is_binary(sha256),
    do: @sandbox_template_prefix <> sha256

  def sandbox_template(%Image{}), do: nil

  @doc """
  A message naming every invalid field of a failed registration.
  """
  def registration_error_message(%Changeset{} = changeset) do
    details =
      changeset
      |> Tuist.Ecto.Utils.errors_on()
      |> Enum.map_join("; ", fn {field, messages} -> "#{field} #{Enum.join(messages, ", ")}" end)

    "The image registration is invalid: #{details}"
  end

  @doc "An image as the REST API and the MCP tools return it."
  def serialize(%Image{} = image) do
    image
    |> Map.take([:id, :name, :source, :target_platform, :state, :build_id, :build_error, :build_message])
    |> Map.merge(%{
      sandbox_template: sandbox_template(image),
      inserted_at: DateTime.to_iso8601(image.inserted_at),
      updated_at: DateTime.to_iso8601(image.updated_at)
    })
  end

  @doc """
  The account's converted image whose artifact `template` names. Other
  accounts' images never match, though a node may hold the same template.
  """
  def runnable(%Account{id: account_id}, @sandbox_template_prefix <> sha256) do
    if Regex.match?(~r/\A[0-9a-f]{64}\z/, sha256) do
      query =
        from i in Image,
          where:
            i.account_id == ^account_id and i.state == "converted" and
              fragment("?->>'sha256'", i.artifact) == ^sha256,
          limit: 1

      case Repo.one(query) do
        %Image{} = image -> {:ok, image}
        nil -> {:error, :not_found}
      end
    else
      {:error, :not_found}
    end
  end

  def runnable(_account, _template), do: {:error, :not_found}

  @doc """
  The sandbox template of the account's converted image `id`, for an agent
  environment to select. Call it inside the transaction that writes the
  selection: it holds the image row until that commits, so
  `expire_unless_selected/2` cannot expire it in between.
  """
  def lock_sandbox_template(%Account{id: account_id}, id) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %Image{} = image <-
           Repo.one(
             from i in Image,
               where: i.id == ^id and i.account_id == ^account_id and i.state == "converted",
               lock: "FOR SHARE"
           ),
         template when is_binary(template) <- sandbox_template(image) do
      {:ok, template}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc """
  Expires the converted image `id` of build `build_id` once its artifact is
  due, unless an agent environment selects it: its sessions boot the
  artifact's template, so it is kept for as long as one does. Answers
  `:selected` for a kept image, else `:expired`, also when there was nothing
  to expire.
  """
  def expire_unless_selected(id, build_id) do
    Repo.transaction(fn ->
      image =
        Repo.one(
          from i in Image, where: i.id == ^id and i.build_id == ^build_id and i.state == "converted", lock: "FOR UPDATE"
        )

      cond do
        is_nil(image) ->
          :expired

        Repo.exists?(from e in AgentEnvironment, where: e.account_image_id == ^id) ->
          :selected

        true ->
          image
          |> Changeset.change(state: "expired", artifact: nil, updated_at: DateTime.utc_now(:second))
          |> Repo.update!()

          :expired
      end
    end)
  end

  # A converted image passed the guest contract; an expired one did too and
  # only lost its sandbox artifact. Runners pull the OCI source itself, so
  # both can run CI.
  @runner_states ~w(converted expired)

  @doc """
  The account's image a runner profile may run: one that passed the guest
  contract. Runners pull its OCI source, not the converted artifact.
  """
  def runner_image(%{id: account_id}, id) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %Image{} = image <-
           Repo.one(from i in Image, where: i.id == ^id and i.account_id == ^account_id and i.state in @runner_states) do
      {:ok, image}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc "Whether a runner can run `image` (`runner_image/2`)."
  def runner_image?(%Image{state: state}), do: state in @runner_states

  def list(%Account{id: account_id}) do
    Repo.all(from i in Image, where: i.account_id == ^account_id, order_by: i.name)
  end

  def get(%Account{id: account_id}, id) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %Image{} = image <- Repo.get_by(Image, account_id: account_id, id: id) do
      {:ok, image}
    else
      _ -> {:error, :not_found}
    end
  end

  def register(%Account{id: account_id}, attrs) do
    changeset = Image.changeset(%Image{account_id: account_id}, attrs)

    if changeset.valid? do
      Repo.transaction(fn ->
        # Serialize the cap and name reservation across web replicas. No external
        # work is performed while holding this account lock.
        Repo.one!(from a in Account, where: a.id == ^account_id, lock: "FOR UPDATE")
        name = Changeset.get_field(changeset, :name)
        source = Changeset.get_field(changeset, :source)

        case Repo.get_by(Image, account_id: account_id, name: name) do
          %Image{source: ^source} = image ->
            image

          %Image{} ->
            Repo.rollback(Changeset.add_error(changeset, :name, "already refers to a different source"))

          nil ->
            insert_under_limit(changeset, account_id)
        end
      end)
    else
      {:error, changeset}
    end
  end

  defp insert_under_limit(changeset, account_id) do
    if Repo.aggregate(from(i in Image, where: i.account_id == ^account_id), :count) >= @max_per_account do
      Repo.rollback(Changeset.add_error(changeset, :name, "cannot exceed #{@max_per_account} images per account"))
    end

    case Repo.insert(changeset) do
      {:ok, image} -> image
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end

  def delete(%Account{id: account_id}, id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} ->
        result =
          Repo.transaction(fn ->
            Repo.one!(from a in Account, where: a.id == ^account_id, lock: "FOR UPDATE")

            case Repo.get_by(Image, account_id: account_id, id: id) do
              nil -> Repo.rollback(:not_found)
              %Image{state: state} when state in ["queued", "building"] -> Repo.rollback(:build_in_progress)
              image -> delete_unused!(image)
            end
          end)

        case result do
          {:ok, _} -> :ok
          error -> error
        end

      _ ->
        {:error, :not_found}
    end
  end

  # A runner profile or agent environment that runs the image keeps it: its
  # jobs or sessions would otherwise have no image to run. The foreign keys
  # settle one that selects the image concurrently with this delete.
  defp delete_unused!(%Image{id: id} = image) do
    if Repo.exists?(from p in Profile, where: p.account_image_id == ^id) or
         Repo.exists?(from e in AgentEnvironment, where: e.account_image_id == ^id),
       do: Repo.rollback(:in_use)

    image
    |> Changeset.change()
    |> Changeset.foreign_key_constraint(:id, name: :runner_profiles_account_image_id_fkey)
    |> Changeset.foreign_key_constraint(:id, name: :sandbox_agent_environments_account_image_id_fkey)
    |> Repo.delete()
    |> case do
      {:ok, image} -> image
      {:error, _changeset} -> Repo.rollback(:in_use)
    end
  end
end
