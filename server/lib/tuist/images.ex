defmodule Tuist.Images do
  @moduledoc """
  Account image source registrations shared by runners and sandboxes.

  Sources are immutable and digest-pinned. Registration validates the reference,
  not its availability, anonymous pull access, architecture or guest contract.
  Nothing fetches or executes an image here, and registered images cannot yet be
  selected by a runner or sandbox. Callers authorize the account before entering
  this context; every lookup and deletion also scopes by that account.
  """

  import Ecto.Query

  alias Ecto.Changeset
  alias Tuist.Accounts.Account
  alias Tuist.Images.Image
  alias Tuist.Repo

  @max_per_account 20

  def max_per_account, do: @max_per_account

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
              image -> Repo.delete!(image)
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
end
