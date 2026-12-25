defmodule TuistWeb.MembersLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: false
  use TuistTestSupport.Cases.LiveCase
  use Mimic

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Tuist.Accounts
  alias Tuist.Accounts.Invitation
  alias Tuist.Environment
  alias TuistTestSupport.Fixtures.AccountsFixtures

  setup %{conn: conn} do
    user = AccountsFixtures.user_fixture(handle: "admin#{System.unique_integer([:positive])}")

    %{account: account} =
      organization =
      AccountsFixtures.organization_fixture(
        name: "test-org",
        creator: user,
        preload: [:account]
      )

    conn =
      conn
      |> assign(:selected_account, account)
      |> log_in_user(user)

    %{conn: conn, user: user, organization: organization, account: account}
  end

  test "create, resend, bulk and web invites share a cancellation-proof email budget", %{
    conn: conn,
    user: user,
    organization: organization,
    account: account
  } do
    stub(Environment, :mail_configured?, fn -> true end)
    stub(Environment, :mailing_from_address, fn -> "noreply@tuist.dev" end)
    email = "shared-#{user.id}@example.com"
    opts = %{inviter: user, to: organization, url: &"/auth/invitations/#{&1}"}
    parent = self()

    stub(Bamboo.TestAdapter, :deliver, fn email, config ->
      send(parent, {:invitation_email, email})
      Mimic.call_original(Bamboo.TestAdapter, :deliver, [email, config])
    end)

    {:ok, invitation} = Accounts.invite_user_to_organization(email, opts)
    assert_receive {:invitation_email, _}
    assert {:error, _} = Accounts.resend_invitation(invitation, %{url: opts.url, inviter: user})
    {:ok, view, _} = live(conn, "/#{account.name}/members")
    assert render_hook(view, "resend_invite", %{"id" => invitation.id}) =~ "Too many invitations"
    assert Accounts.get_invitation_by_id(invitation.id).token == invitation.token
    Accounts.cancel_invitation(invitation)
    assert {:error, _, _, _} = Accounts.invite_users_to_organization([String.upcase(email)], opts)
    html = render_submit(view, "invite-members", %{"invitation" => %{"invitee_email" => email}})
    assert html =~ "Too many invitations"
    refute_receive {:invitation_email, _}
    refute Tuist.Repo.exists?(from(i in Invitation, where: i.organization_id == ^organization.id))
  end

  describe "revoke_invite" do
    test "does not allow revoking an invitation belonging to a different organization", %{
      conn: conn,
      account: account
    } do
      # Given: an invitation on a completely different organization
      other_user = AccountsFixtures.user_fixture()
      other_org = AccountsFixtures.organization_fixture(creator: other_user, preload: [:account])

      {:ok, other_invitation} =
        Accounts.invite_user_to_organization(
          "victim@example.com",
          %{
            inviter: other_user,
            to: other_org,
            url: &"/auth/invitations/#{&1}"
          }
        )

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/members")

      # When: the user sends a revoke event with the other org's invitation ID
      render_hook(lv, "revoke_invite", %{"id" => other_invitation.id})

      # Then: the invitation should still exist
      assert Accounts.get_invitation_by_id(other_invitation.id)
    end
  end

  describe "resend_invite" do
    test "does not allow resending an invitation belonging to a different organization", %{
      conn: conn,
      account: account
    } do
      other_user = AccountsFixtures.user_fixture()
      other_org = AccountsFixtures.organization_fixture(creator: other_user, preload: [:account])

      {:ok, other_invitation} =
        Accounts.invite_user_to_organization(
          "victim@example.com",
          %{
            inviter: other_user,
            to: other_org,
            url: &"/auth/invitations/#{&1}"
          },
          token: "other-org-token"
        )

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/members")

      render_hook(lv, "resend_invite", %{"id" => other_invitation.id})

      assert Accounts.get_invitation_by_id(other_invitation.id).token == "other-org-token"
    end

    test "refreshes the invitation and reveals the new link", %{
      conn: conn,
      user: user,
      organization: organization,
      account: account
    } do
      {:ok, invitation} =
        Accounts.invite_user_to_organization(
          "invitee@example.com",
          %{
            inviter: user,
            to: organization,
            url: &"/auth/invitations/#{&1}"
          },
          token: "old-token"
        )

      stub(Environment, :mail_configured?, fn -> true end)

      expect(Accounts.UserNotifier, :deliver_invitation, fn invitee_email, opts ->
        assert invitee_email == "invitee@example.com"
        assert opts.url =~ "/auth/invitations/"
        refute opts.url =~ "old-token"
        :ok
      end)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/members")

      html = render_hook(lv, "resend_invite", %{"id" => invitation.id})
      resent_invitation = Accounts.get_invitation_by_id(invitation.id)

      assert resent_invitation.token != "old-token"
      assert html =~ "Invitation link"
      assert html =~ "/auth/invitations/#{resent_invitation.token}"
      assert html =~ "emailed this invitation to invitee@example.com"
    end
  end

  test "a member allowed to invite people can't renew an Admin invitation or see its link", %{
    user: admin,
    organization: organization,
    account: account
  } do
    opts = %{inviter: admin, to: organization, url: &"/auth/invitations/#{&1}"}
    {:ok, for_admin} = Accounts.invite_user_to_organization("admin@example.com", opts, role: :admin)
    {:ok, for_user} = Accounts.invite_user_to_organization("user@example.com", opts, role: :user)
    member = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(member, organization, role: :user)
    role = organization |> Accounts.organization_roles() |> Enum.find(&(&1.preset == :user))

    {:ok, _} =
      Accounts.update_organization_role(role, %{
        permissions: ["account:invitations:read", "account:invitations:write" | role.permissions]
      })

    {:ok, view, _html} = build_conn() |> log_in_user(member) |> live(~p"/#{account.name}/members")
    html = view |> element("[phx-value-tab='invitations']") |> render_click()

    assert html =~ "admin@example.com"
    refute html =~ for_admin.token
    refute html =~ "resend-invite-#{for_admin.id}"
    assert html =~ for_user.token

    render_hook(view, "resend_invite", %{"id" => for_admin.id})
    assert Accounts.get_invitation_by_id(for_admin.id).token == for_admin.token
    render_hook(view, "resend_invite", %{"id" => for_user.id})
    refute Accounts.get_invitation_by_id(for_user.id).token == for_user.token
  end

  describe "invitations table" do
    test "surfaces a copy-able invite link so members can be onboarded without email delivery", %{
      conn: conn,
      user: user,
      organization: organization,
      account: account
    } do
      # Given: a pending invitation to the current organization
      {:ok, invitation} =
        Accounts.invite_user_to_organization(
          "invitee@example.com",
          %{
            inviter: user,
            to: organization,
            url: &"/auth/invitations/#{&1}"
          }
        )

      # When: visiting the members page and switching to the invitations tab
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/members")

      html =
        lv
        |> element("[phx-value-tab='invitations']")
        |> render_click()

      # Then: the invitation row exposes the acceptance link for the clipboard action
      assert html =~ "copy-invite-link-#{invitation.id}"
      assert html =~ "/auth/invitations/#{invitation.token}"
      assert html =~ "Resend invitation"
    end

    test "shows expired invitations as expired and hides the stale copy action", %{
      conn: conn,
      user: user,
      organization: organization,
      account: account
    } do
      {:ok, invitation} =
        Accounts.invite_user_to_organization(
          "expired@example.com",
          %{
            inviter: user,
            to: organization,
            url: &"/auth/invitations/#{&1}"
          }
        )

      expired_at =
        NaiveDateTime.utc_now()
        |> NaiveDateTime.add(-(Invitation.validity_days() + 1) * 24 * 60 * 60, :second)
        |> NaiveDateTime.truncate(:second)

      Tuist.Repo.update_all(
        from(i in Invitation, where: i.id == ^invitation.id),
        set: [updated_at: expired_at]
      )

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/members")

      html =
        lv
        |> element("[phx-value-tab='invitations']")
        |> render_click()

      assert html =~ "Expired"
      assert html =~ ~s(data-status="disabled")
      assert html =~ "resend-invite-#{invitation.id}"
      refute html =~ "copy-invite-link-#{invitation.id}"
    end

    test "reveals the invite link and notes no email was sent when mail is not configured", %{
      conn: conn,
      organization: organization,
      account: account
    } do
      stub(Environment, :mail_configured?, fn -> false end)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/members")

      html =
        lv
        |> form("#invite-member-form", invitation: %{invitee_email: "newcomer@example.com"})
        |> render_submit()

      # Then: the modal swaps to a confirmation that surfaces the acceptance link
      invitation =
        Accounts.get_invitation_by_invitee_email_and_organization(
          "newcomer@example.com",
          organization
        )

      assert html =~ "Invitation link"
      assert html =~ "/auth/invitations/#{invitation.token}"
      assert html =~ "invite-member-form-copy-invitation-link"
      assert html =~ "Share this link with newcomer@example.com so they can join"
    end

    test "tells the inviter an email was sent when mail is configured", %{
      conn: conn,
      account: account
    } do
      stub(Environment, :mail_configured?, fn -> true end)
      stub(Accounts.UserNotifier, :deliver_invitation, fn _email, _opts -> :ok end)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/members")

      html =
        lv
        |> form("#invite-member-form", invitation: %{invitee_email: "emailed@example.com"})
        |> render_submit()

      assert html =~ "Invitation link"
      assert html =~ "emailed this invitation to emailed@example.com"
    end
  end

  describe "members table" do
    test "rejects a user who does not belong to the organization", %{conn: conn} do
      victim_admin = AccountsFixtures.user_fixture()
      victim_member = AccountsFixtures.user_fixture(email: "victim-member@example.com")

      victim_organization =
        AccountsFixtures.organization_fixture(creator: victim_admin, preload: [:account])

      Accounts.add_user_to_organization(victim_member, victim_organization)

      assert_raise TuistWeb.Errors.UnauthorizedError, fn ->
        live(conn, ~p"/#{victim_organization.account.name}/members")
      end
    end

    test "does not let a regular member forge member-management events", %{
      organization: organization,
      account: account
    } do
      regular_user = AccountsFixtures.user_fixture()
      managed_user = AccountsFixtures.user_fixture()
      Accounts.add_user_to_organization(regular_user, organization, role: :user)
      Accounts.add_user_to_organization(managed_user, organization, role: :user)

      conn = log_in_user(build_conn(), regular_user)
      {:ok, live_view, _html} = live(conn, ~p"/#{account.name}/members")

      render_hook(live_view, "select-member-role", %{"member_id" => to_string(managed_user.id), "role" => "admin"})
      render_hook(live_view, "save-member-role", %{"member-id" => to_string(managed_user.id)})

      assert Accounts.get_user_role_in_organization(managed_user, organization).name == "user"

      render_hook(live_view, "confirm-remove-member", %{"member-id" => to_string(managed_user.id)})

      assert Accounts.get_user_role_in_organization(managed_user, organization).name == "user"

      render_submit(live_view, "invite-members", %{
        "invitation" => %{"invitee_email" => "forged-invite@example.com"}
      })

      refute Accounts.get_invitation_by_invitee_email_and_organization(
               "forged-invite@example.com",
               organization
             )
    end

    test "doesn't let a member allowed to manage members demote or remove an admin", %{
      user: admin,
      organization: organization,
      account: account
    } do
      [manager, colleague, promoted] = for _ <- 1..3, do: AccountsFixtures.user_fixture()
      for member <- [manager, colleague, promoted], do: Accounts.add_user_to_organization(member, organization)
      role = organization |> Accounts.organization_roles() |> Enum.find(&(&1.preset == :user))
      {:ok, _} = Accounts.update_organization_role(role, %{permissions: ["account:members:write" | role.permissions]})

      {:ok, view, _html} = build_conn() |> log_in_user(manager) |> live(~p"/#{account.name}/members")
      # Made an admin after the page listed them as a user.
      {:ok, _} = Accounts.update_user_role_in_organization(promoted, organization, :admin)

      for target <- [admin, promoted] do
        id = to_string(target.id)
        render_hook(view, "select-member-role", %{"member_id" => id, "role" => "viewer"})
        render_hook(view, "save-member-role", %{"member-id" => id})
        assert Accounts.get_user_role_in_organization(target, organization).name == "admin"

        html = render_hook(view, "confirm-remove-member", %{"member-id" => id})
        assert Accounts.get_user_role_in_organization(target, organization).name == "admin"
        assert html =~ "Only an admin can change another admin&#39;s role or remove them."
      end

      refute has_element?(view, "#member-actions-#{admin.id}")
      assert has_element?(view, "#member-actions-#{colleague.id}")

      render_hook(view, "confirm-remove-member", %{"member-id" => to_string(colleague.id)})
      refute Accounts.get_user_role_in_organization(colleague, organization)
    end

    test "explains why the organization's last admin can't remove themselves or step down", %{
      conn: conn,
      user: user,
      organization: organization,
      account: account
    } do
      {:ok, live_view, _html} = live(conn, ~p"/#{account.name}/members")

      html = render_hook(live_view, "confirm-remove-member", %{"member-id" => to_string(user.id)})

      assert html =~ "The organization needs at least one admin."
      assert Accounts.get_user_role_in_organization(user, organization).name == "admin"

      render_hook(live_view, "select-member-role", %{"member_id" => to_string(user.id), "role" => "user"})
      render_hook(live_view, "save-member-role", %{"member-id" => to_string(user.id)})

      assert Accounts.get_user_role_in_organization(user, organization).name == "admin"
    end

    test "renders members table with admin and regular users", %{
      conn: conn,
      user: admin_user,
      organization: organization,
      account: account
    } do
      # Given: Add a regular user to the organization
      regular_user =
        AccountsFixtures.user_fixture(handle: "user#{System.unique_integer([:positive])}")

      Accounts.add_user_to_organization(regular_user, organization)

      # When: Visit the members page
      {:ok, lv, html} = live(conn, ~p"/#{account.name}/members")

      # Then: Should render the table with both members
      assert html =~ "Members"
      assert html =~ admin_user.email
      assert html =~ regular_user.email

      # And: Should display roles correctly
      assert has_element?(lv, "#members-table")
      assert has_element?(lv, "tr#member-#{admin_user.id}")
      assert has_element?(lv, "tr#member-#{regular_user.id}")
    end

    test "renders empty state when no members match search", %{
      conn: conn,
      account: account
    } do
      # When: Visit the members page and search for non-existent member
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/members")

      lv
      |> form("form[phx-change='search']", %{search: "nonexistent@example.com"})
      |> render_change()

      # Then: Should show empty state
      assert has_element?(lv, "[data-part=title]", "No members found")
      assert has_element?(lv, "[data-part=subtitle]", "Try changing your search term")
    end

    test "filters members by email", %{
      conn: conn,
      user: admin_user,
      organization: organization,
      account: account
    } do
      # Given: Multiple users in the organization
      user1 =
        AccountsFixtures.user_fixture(
          email: "alice@example.com",
          handle: "alice#{System.unique_integer([:positive])}"
        )

      user2 =
        AccountsFixtures.user_fixture(
          email: "bob@example.com",
          handle: "bob#{System.unique_integer([:positive])}"
        )

      Accounts.add_user_to_organization(user1, organization)
      Accounts.add_user_to_organization(user2, organization)

      # When: Search for a specific email
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/members")

      lv
      |> form("form[phx-change='search']", %{search: "alice@"})
      |> render_change()

      # Then: Should only show matching member
      assert has_element?(lv, "tr#member-#{user1.id}")
      refute has_element?(lv, "tr#member-#{user2.id}")
      refute has_element?(lv, "tr#member-#{admin_user.id}")
    end

    test "filters members by account name", %{
      conn: conn,
      user: admin_user,
      organization: organization,
      account: account
    } do
      # Given: Multiple users in the organization
      user1 =
        AccountsFixtures.user_fixture(handle: "special-user#{System.unique_integer([:positive])}")

      user2 =
        AccountsFixtures.user_fixture(handle: "normal-user#{System.unique_integer([:positive])}")

      Accounts.add_user_to_organization(user1, organization)
      Accounts.add_user_to_organization(user2, organization)

      # When: Search by account name
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/members")

      lv
      |> form("form[phx-change='search']", %{search: "special-"})
      |> render_change()

      # Then: Should only show matching member
      assert has_element?(lv, "tr#member-#{user1.id}")
      refute has_element?(lv, "tr#member-#{user2.id}")
      refute has_element?(lv, "tr#member-#{admin_user.id}")
    end
  end

  describe "invitations pagination" do
    setup %{user: user, organization: organization} do
      invitations =
        for index <- 1..25 do
          {:ok, invitation} =
            Accounts.invite_user_to_organization(
              "invitee-#{String.pad_leading("#{index}", 2, "0")}@example.com",
              %{inviter: user, to: organization, url: &"/auth/invitations/#{&1}"}
            )

          Tuist.Repo.update_all(
            from(i in Invitation, where: i.id == ^invitation.id),
            set: [created_at: NaiveDateTime.add(~N[2026-01-01 00:00:00], index, :hour)]
          )

          invitation
        end

      %{invitations: Enum.reverse(invitations)}
    end

    test "renders one page of invitations at a time", %{conn: conn, account: account, invitations: invitations} do
      # When
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/members")
      lv |> element("[phx-value-tab='invitations']") |> render_click()

      # Then
      assert_patched(lv, ~p"/#{account.name}/members?tab=invitations")
      assert has_element?(lv, "#invite-actions-#{hd(invitations).id}")
      assert has_element?(lv, "#invite-actions-#{Enum.at(invitations, 19).id}")
      refute has_element?(lv, "#invite-actions-#{Enum.at(invitations, 20).id}")
      assert has_element?(lv, ".noora-pagination-group")

      # When
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/members?tab=invitations&page=2")

      # Then
      refute has_element?(lv, "#invite-actions-#{hd(invitations).id}")
      assert has_element?(lv, "#invite-actions-#{Enum.at(invitations, 20).id}")
      assert has_element?(lv, "#invite-actions-#{List.last(invitations).id}")
    end

    test "searches across every invitation, not only the current page", %{
      conn: conn,
      account: account,
      invitations: invitations
    } do
      oldest = List.last(invitations)
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/members?tab=invitations")

      # When
      lv
      |> form("form[phx-change='search']", %{search: oldest.invitee_email})
      |> render_change()

      # Then
      assert has_element?(lv, "#invite-actions-#{oldest.id}")
      refute has_element?(lv, "#invite-actions-#{hd(invitations).id}")
      refute has_element?(lv, ".noora-pagination-group")
    end
  end

  describe "members pagination" do
    setup %{organization: organization} do
      members =
        for index <- 1..25 do
          user =
            AccountsFixtures.user_fixture(
              handle: "zz-member-#{String.pad_leading("#{index}", 2, "0")}-#{System.unique_integer([:positive])}"
            )

          Accounts.add_user_to_organization(user, organization)
          user
        end

      %{members: members}
    end

    test "renders one page of members at a time", %{conn: conn, account: account, members: members, user: admin_user} do
      # When
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/members")

      # Then
      assert has_element?(lv, "tr#member-#{admin_user.id}")
      assert has_element?(lv, "tr#member-#{Enum.at(members, 18).id}")
      refute has_element?(lv, "tr#member-#{Enum.at(members, 19).id}")
      assert has_element?(lv, ".noora-pagination-group")

      # When
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/members?page=2")

      # Then
      refute has_element?(lv, "tr#member-#{admin_user.id}")
      assert has_element?(lv, "tr#member-#{Enum.at(members, 19).id}")
      assert has_element?(lv, "tr#member-#{List.last(members).id}")
    end

    test "searches across every member, not only the current page", %{conn: conn, account: account, members: members} do
      last_member = List.last(members)
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/members?page=1")

      # When
      lv
      |> form("form[phx-change='search']", %{search: last_member.account.name})
      |> render_change()

      # Then
      assert has_element?(lv, "tr#member-#{last_member.id}")
      refute has_element?(lv, "tr#member-#{hd(members).id}")
      refute has_element?(lv, ".noora-pagination-group")
    end
  end

  describe "avatar rendering" do
    test "renders avatar for member with consecutive delimiters in account name", %{
      conn: conn,
      organization: organization,
      account: account
    } do
      # Given: A user with consecutive delimiters in their account name
      # This causes String.split to produce empty strings, and String.first("") returns nil
      user_with_delimiters =
        AccountsFixtures.user_fixture(handle: "test--user#{System.unique_integer([:positive])}")

      Accounts.add_user_to_organization(user_with_delimiters, organization)

      # When: Visit the members page
      # Then: Should render without crashing (previously caused FunctionClauseError in String.upcase)
      {:ok, lv, html} = live(conn, ~p"/#{account.name}/members")

      assert html =~ "Members"
      assert has_element?(lv, "tr#member-#{user_with_delimiters.id}")
    end
  end

  describe "members table row_key" do
    test "correctly generates unique row keys for list structure", %{
      conn: conn,
      user: admin_user,
      organization: organization,
      account: account
    } do
      # Given: Multiple users in the organization
      user1 = AccountsFixtures.user_fixture(handle: "user1#{System.unique_integer([:positive])}")
      user2 = AccountsFixtures.user_fixture(handle: "user2#{System.unique_integer([:positive])}")

      Accounts.add_user_to_organization(user1, organization)
      Accounts.add_user_to_organization(user2, organization)

      # When: Visit the members page
      {:ok, lv, html} = live(conn, ~p"/#{account.name}/members")

      # Then: Each row should have a unique id generated from the member's ID
      # This verifies the row_key function is working correctly with the [user, role] list structure
      assert has_element?(lv, "tr#member-#{admin_user.id}")
      assert has_element?(lv, "tr#member-#{user1.id}")
      assert has_element?(lv, "tr#member-#{user2.id}")

      # And: Should render the table without errors
      assert html =~ "Members"
      assert html =~ admin_user.email
      assert html =~ user1.email
      assert html =~ user2.email
    end
  end

  describe "viewer role" do
    setup do
      stub(Environment, :mail_configured?, fn -> false end)
      :ok
    end

    test "invites a member as a viewer", %{conn: conn, account: account, organization: organization} do
      # Given
      invitee = AccountsFixtures.user_fixture(email: "viewer@example.com")
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/members")

      # When — the role is a dropdown rather than a form field, so it is picked
      # before the form is submitted.
      render_hook(lv, "select-invite-role", %{"role" => "viewer"})

      lv
      |> element("#invite-member-form")
      |> render_submit(%{"invitation" => %{"invitee_email" => "viewer@example.com"}})

      # Then
      invitation = Accounts.get_invitation_by_invitee_email_and_organization("viewer@example.com", organization)
      assert invitation.role == "viewer"

      Accounts.accept_invitation(%{
        invitation: invitation,
        invitee: invitee,
        organization: organization
      })

      assert Accounts.organization_viewer?(invitee, organization)
    end

    test "changes an existing member's role to viewer", %{
      conn: conn,
      account: account,
      organization: organization
    } do
      # Given
      member = AccountsFixtures.user_fixture(handle: "member#{System.unique_integer([:positive])}")
      Accounts.add_user_to_organization(member, organization)
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/members")

      # When
      render_hook(lv, "select-member-role", %{"member_id" => "#{member.id}", "role" => "viewer"})
      render_hook(lv, "save-member-role", %{"member-id" => "#{member.id}"})

      # Then
      assert Accounts.organization_viewer?(member, organization)
      refute Accounts.organization_user?(member, organization)
    end
  end
end
