defmodule Tuist.Authorization.Access do
  @moduledoc """
  What a user may do in one account, resolved once.

  `for/2` resolves the user's role in the account that owns the object, and
  callers ask the result questions: `permits?/2` for a permission key,
  `member?/1` for membership, and `preset?/2` for the few rules tied to a preset
  role (features that have no permission key yet, the last-admin guard). How
  the access is built (today one preset role, its permissions read from the
  organization's `Tuist.Accounts.OrganizationRole` row) stays inside this
  module, so combined roles later change only `for/2`.

  The owner of a personal account holds the `admin` preset there, with every
  permission. An organization without a row for the member's role (one created
  by a server that predates the rows) grants that role's defaults from
  `Tuist.Authorization.Permissions`.
  """
  alias Tuist.Accounts
  alias Tuist.Accounts.Account
  alias Tuist.Accounts.Organization
  alias Tuist.Accounts.User
  alias Tuist.Authorization.Permissions
  alias Tuist.Projects.Project

  defstruct [:account_id, :preset, permissions: MapSet.new()]

  @doc """
  Resolves the user's access to the account that owns `object`, an `Account`,
  a `Project`, or `%{id: account_id}`. Anything else resolves to no access.
  """
  def for(%User{} = user, object) do
    :telemetry.span([:tuist, :authorization, :access], %{}, fn ->
      access = resolve(user, account(object))
      {access, %{preset: access.preset}}
    end)
  end

  def for(_subject, _object), do: %__MODULE__{}

  @doc "Whether the access holds the permission `key`."
  def permits?(%__MODULE__{permissions: permissions}, key), do: MapSet.member?(permissions, key)

  @doc "Whether the access may manage the account's billing (`account:billing:write`)."
  def manage_billing?(access), do: permits?(access, "account:billing:write")

  @doc "Whether the access may create and revoke the account's tokens (`account:tokens:write`)."
  def manage_tokens?(access), do: permits?(access, "account:tokens:write")

  @doc """
  Whether the access may change what the User role allows, or make someone an
  admin. Only the Admin role may: a permission that granted either would let a
  member raise their own access.
  """
  def admin?(access), do: preset?(access, :admin)

  @doc "Whether the access comes from a role that can write, so its credentials work at all: any but Viewer."
  def contributes?(access), do: preset?(access, :admin) or preset?(access, :user)

  @doc "Whether the access belongs to a member of the account, in any role."
  def member?(%__MODULE__{preset: preset}), do: not is_nil(preset)

  @doc """
  Whether the access comes from the given preset role. Only for rules tied to a
  preset, such as features without a permission key; check keys otherwise.
  """
  def preset?(%__MODULE__{preset: preset}, expected), do: preset == expected

  defp resolve(_user, nil), do: %__MODULE__{}

  # `Accounts.organization_deleted?/1`
  defp resolve(_user, %Account{organization_deleted_at: deleted_at} = account) when not is_nil(deleted_at),
    do: %__MODULE__{account_id: account.id}

  defp resolve(%User{id: user_id}, %Account{user_id: user_id} = account) when not is_nil(user_id) do
    %__MODULE__{account_id: account.id, preset: :admin, permissions: Permissions.for_preset(:admin)}
  end

  defp resolve(%User{} = user, %Account{organization: %Organization{} = organization} = account) do
    case Accounts.organization_role(user, organization) do
      {name, permissions} when name in ["admin", "user", "viewer"] ->
        preset = String.to_existing_atom(name)
        %__MODULE__{account_id: account.id, preset: preset, permissions: permissions(preset, permissions)}

      _ ->
        %__MODULE__{account_id: account.id}
    end
  end

  defp resolve(_user, %Account{} = account), do: %__MODULE__{account_id: account.id}

  defp permissions(preset, nil), do: Permissions.for_preset(preset)

  # Admin holds every key, also in a row that lacks a new one because a server
  # from before the key stored it after the key's migration ran.
  defp permissions(:admin, _permissions), do: Permissions.for_preset(:admin)

  # A viewer never holds more than the defaults, also in a row stored before a
  # default was removed.
  defp permissions(:viewer, permissions),
    do: MapSet.intersection(MapSet.new(permissions), Permissions.for_preset(:viewer))

  defp permissions(_preset, permissions), do: MapSet.new(permissions)

  # Uses the account the caller preloaded with its organization, so the check
  # does not read it back, and falls back to reading it by id.
  defp account(%Account{organization: %Organization{}} = account), do: account
  defp account(%Account{organization_id: nil, user_id: user_id} = account) when not is_nil(user_id), do: account
  defp account(%Account{id: id}), do: load_account(id)
  defp account(%Project{account: %Account{} = account}), do: account(account)
  defp account(%Project{account_id: account_id}), do: load_account(account_id)

  defp account(%{id: account_id} = object) when is_integer(account_id) and not is_struct(object),
    do: load_account(account_id)

  defp account(_), do: nil

  defp load_account(nil), do: nil

  defp load_account(account_id) do
    case Accounts.get_account_by_id(account_id, preload: [:organization]) do
      {:ok, account} -> account
      {:error, :not_found} -> nil
    end
  end
end
