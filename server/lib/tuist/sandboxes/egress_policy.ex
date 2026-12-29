defmodule Tuist.Sandboxes.EgressPolicy do
  @moduledoc """
  A named egress policy of an account (`Tuist.Sandboxes.EgressPolicies`):
  rules in `Tuist.Sandboxes.Egress`'s shape (`egress`, never nil), and
  whether new Linux sandboxes that name no policy get it (`default`, at most
  one per account). Sandboxes copy the rules when they are created, so an
  edit changes only the sandboxes created after it.
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias Tuist.Accounts.Account
  alias Tuist.Accounts.User
  alias Tuist.Sandboxes.Egress

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  # Lowercase letters, digits and dashes, as in `--egress-policy ci-github`.
  @name ~r/\A[a-z0-9][a-z0-9-]{0,62}\z/

  schema "sandbox_egress_policies" do
    field :name, :string
    field :egress, :map
    field :default, :boolean, default: false

    belongs_to :account, Account, type: :id
    belongs_to :created_by_user, User, type: :id

    timestamps(type: :utc_datetime)
  end

  def changeset(policy, attrs) do
    policy
    |> cast(attrs, [:name, :egress, :default, :account_id, :created_by_user_id])
    |> validate_required([:name, :egress, :account_id])
    |> validate_format(:name, @name,
      message: "must be lowercase letters, digits and dashes, starting with a letter or digit, at most 63 characters"
    )
    |> validate_change(:name, fn :name, name ->
      # A policy is named by its ID or its name in the API and CLI.
      if match?({:ok, _}, cast_id(name)), do: [name: "can't be a UUID"], else: []
    end)
    |> validate_egress()
    |> unique_constraint([:account_id, :name], error_key: :name, message: "is taken by another policy")
  end

  @doc """
  The policy ID `ref` spells, or `:error` when it is a name. `Ecto.UUID.cast/1`
  takes any 16 bytes as a raw UUID, which a 16-character name is.
  """
  def cast_id(ref) when byte_size(ref) == 16, do: :error
  def cast_id(ref), do: Ecto.UUID.cast(ref)

  defp validate_egress(changeset) do
    case fetch_change(changeset, :egress) do
      {:ok, egress} when not is_nil(egress) ->
        case Egress.normalize(egress) do
          {:ok, normalized} -> put_change(changeset, :egress, normalized)
          {:error, message} -> add_error(changeset, :egress, message)
        end

      _ ->
        changeset
    end
  end
end
