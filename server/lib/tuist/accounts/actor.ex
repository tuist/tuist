defmodule Tuist.Accounts.Actor do
  @moduledoc """
  Who an account ID credits in "ran by", "uploaded by" and similar records: the
  person whose `users.identity_id` it is, or else the account itself, for
  records made with an organization's own credentials (`user_id` is nil then).

  Reads the `account_actors` view. An organization keeps the ID of the person
  who signed up with it, so load this and not the account to name an author.
  """
  use Ecto.Schema

  alias Tuist.Accounts.User

  @primary_key {:id, :id, autogenerate: false}
  schema "account_actors" do
    field :name, :string
    belongs_to :user, User
  end

  def from_user(%User{} = user) do
    %__MODULE__{id: user.identity_id, name: user.username, user_id: user.id}
  end
end
