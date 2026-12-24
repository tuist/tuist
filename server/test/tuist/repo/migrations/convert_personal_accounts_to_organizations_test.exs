Code.require_file(
  Path.expand(
    "../../../../priv/repo/migrations/20261231270000_convert_personal_accounts_to_organizations.exs",
    __DIR__
  )
)

defmodule Tuist.Repo.Migrations.ConvertPersonalAccountsToOrganizationsTest do
  use TuistTestSupport.Cases.DataCase, async: true

  import Ecto.Query
  import TuistTestSupport.Fixtures.AccountsFixtures

  alias Tuist.Accounts
  alias Tuist.Accounts.Account
  alias Tuist.Repo
  alias Tuist.Repo.Migrations.ConvertPersonalAccountsToOrganizations, as: Migration

  test "converts every personal account across batches as converting one does" do
    [reference | personal] = for _ <- 1..6, do: long_standing_user_fixture()
    {:ok, _} = Accounts.convert_personal_account_to_organization(reference.account)
    without_organization = user_fixture()
    {:ok, organization} = Accounts.get_organization_by_id(without_organization.account.organization_id)
    Accounts.delete_organization!(organization)

    untouched_ids = [
      reference.account.id,
      user_fixture().account.id,
      organization_fixture().account.id,
      without_organization.account.id
    ]

    untouched = accounts(untouched_ids)

    assert Migration.convert_all(Repo, 2) == :ok

    for user <- personal do
      account = Accounts.get_account_from_user(user)
      kept = Account.__schema__(:fields) -- [:organization_id, :updated_at]
      assert Map.take(account, kept) == Map.take(user.account, kept)
      assert organization_rows(account) == organization_rows(Accounts.get_account_from_user(reference))
      {:ok, organization} = Accounts.get_organization_by_id(account.organization_id)
      assert organization.created_at == ~N[2024-03-05 10:00:00]
      assert Accounts.organization_admin?(user, organization)
    end

    assert accounts(untouched_ids) == untouched

    converted = accounts(Enum.map(personal, & &1.account.id))
    assert Migration.convert_all(Repo, 2) == :ok
    assert accounts(Enum.map(personal, & &1.account.id)) == converted
  end

  defp long_standing_user_fixture do
    user = personal_user_fixture()
    Repo.update_all(from(a in Account, where: a.id == ^user.account.id), set: [created_at: ~N[2024-03-05 10:00:00]])
    Repo.preload(user, :account, force: true)
  end

  defp accounts(ids), do: Repo.all(from(a in Account, where: a.id in ^ids, order_by: a.id))

  # Everything a conversion writes, without IDs and the time it ran.
  defp organization_rows(%Account{organization_id: id, user_id: user_id}) do
    ignored = ~w(id organization_id resource_id updated_at inserted_at member_user_id)

    organization = rows("SELECT to_jsonb(o) FROM organizations o WHERE id = $1", [id])
    presets = rows("SELECT to_jsonb(r) FROM organization_roles r WHERE organization_id = $1 ORDER BY preset", [id])

    memberships =
      rows(
        """
        SELECT jsonb_build_object('name', r.name, 'type', r.resource_type, 'owner', u.user_id = $2)
        FROM roles r JOIN users_roles u ON u.role_id = r.id
        WHERE r.resource_type = 'Organization' AND r.resource_id = $1
        """,
        [id, user_id]
      )

    events =
      rows(
        "SELECT to_jsonb(e) || jsonb_build_object('owner', member_user_id = $2) FROM organization_role_events e WHERE organization_id = $1",
        [id, user_id]
      )

    assert [length(organization), length(presets), length(memberships), length(events)] == [1, 3, 1, 1]
    Enum.map(organization ++ presets ++ memberships ++ events, &Map.drop(&1, ignored))
  end

  defp rows(sql, params), do: sql |> Repo.query!(params) |> Map.fetch!(:rows) |> List.flatten()
end
