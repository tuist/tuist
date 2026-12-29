defmodule Tuist.SCIMTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import TuistTestSupport.Fixtures.AccountsFixtures

  alias Tuist.Accounts
  alias Tuist.Accounts.AccountToken
  alias Tuist.Accounts.OrganizationRoleEvent
  alias Tuist.Accounts.UserToken
  alias Tuist.Authorization
  alias Tuist.Environment
  alias Tuist.SCIM
  alias Tuist.SCIM.Workers.AttachmentNotifierWorker
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  setup :verify_on_exit!

  describe "tokens" do
    test "create_token/2 issues a usable bearer and persists only its hash" do
      organization = organization_fixture(preload: [:account])

      assert {:ok, {token, plaintext}} = SCIM.create_token(organization, %{name: "okta"})
      assert token.account_id == organization.account.id
      assert token.scopes == [AccountToken.scim_scope()]
      assert token.encrypted_token_hash != plaintext
      assert String.starts_with?(plaintext, "tuist_scim_")

      assert {:ok, ^organization, _token} = plaintext |> SCIM.authenticate_token() |> resolve(organization)
    end

    test "authenticate_token/1 rejects generic organization account tokens with the SCIM scope" do
      organization = organization_fixture(preload: [:account])

      {:ok, {_token, plaintext}} =
        Accounts.create_account_token(%{
          account: organization.account,
          scopes: [AccountToken.scim_scope()],
          name: "scim"
        })

      assert {:error, :invalid_token} = SCIM.authenticate_token(plaintext)
    end

    test "authenticate_token/1 rejects the generic form of a SCIM token" do
      organization = organization_fixture()
      {:ok, {_token, plaintext}} = SCIM.create_token(organization, %{name: "x"})

      generic_plaintext = String.replace(plaintext, "tuist_scim_", "tuist_", global: false)

      assert {:error, :invalid_token} = Accounts.account_token(generic_plaintext)
      assert {:error, :invalid_token} = SCIM.authenticate_token(generic_plaintext)
    end

    test "authenticate_token/1 rejects account tokens without the SCIM scope" do
      organization = organization_fixture(preload: [:account])

      {:ok, {_token, plaintext}} =
        Accounts.create_account_token(%{
          account: organization.account,
          scopes: ["project:cache:read"],
          name: "cache"
        })

      assert {:error, :invalid_token} = SCIM.authenticate_token(plaintext)
    end

    test "authenticate_token/1 rejects SCIM-scoped personal account tokens" do
      user = user_fixture(preload: [:account])

      {:ok, {_token, plaintext}} =
        Accounts.create_account_token(%{
          account: user.account,
          scopes: [AccountToken.scim_scope()],
          name: "scim"
        })

      assert {:error, :invalid_token} = SCIM.authenticate_token(plaintext)
    end

    test "authenticate_token/1 rejects a tampered token" do
      organization = organization_fixture()
      {:ok, {_token, plaintext}} = SCIM.create_token(organization, %{name: "x"})

      assert {:error, :invalid_token} = SCIM.authenticate_token(plaintext <> "x")
      assert {:error, :invalid_token} = SCIM.authenticate_token("tuist_scim_not-a-uuid_xxx")
      assert {:error, :invalid_token} = SCIM.authenticate_token("garbage")
    end

    test "revoke_token/1 invalidates the bearer" do
      organization = organization_fixture()
      {:ok, {token, plaintext}} = SCIM.create_token(organization, %{name: "x"})

      {:ok, _} = SCIM.revoke_token(token)

      assert {:error, :invalid_token} = SCIM.authenticate_token(plaintext)
    end
  end

  describe "users" do
    setup do
      organization =
        organization_fixture(sso_login_domain: "scim-example.com", sso_login_domain_verified_at: ~U[2026-07-24 12:00:00Z])

      %{organization: organization}
    end

    test "provision_user/2 creates a new user and adds them to the org as user", %{organization: org} do
      assert {:ok, user} = SCIM.provision_user(org, %{user_name: "alice@scim-example.com"})
      assert user.email == "alice@scim-example.com"
      assert user.active == true
      assert user.provisioned_by_organization_id == org.id
      assert Accounts.belongs_to_organization?(user, org)
      assert %{name: "user"} = Accounts.get_user_role_in_organization(user, org)
    end

    test "provision_user/2 creates a new user whose email-derived handle is already taken", %{organization: org} do
      organization_fixture(name: "taken-handle")

      assert {:ok, user} = SCIM.provision_user(org, %{user_name: "taken-handle@scim-example.com"})
      assert user.account.name == "taken-handle1"
      assert Accounts.belongs_to_organization?(user, org)
    end

    test "provision_user/2 promotes role on an existing user", %{organization: org} do
      existing = user_fixture(email: "bob@scim-example.com")
      :ok = Accounts.add_user_to_organization(existing, org, role: :user)

      assert {:ok, _} = SCIM.provision_user(org, %{user_name: "bob@scim-example.com", role: :admin})
      assert %{name: "admin"} = Accounts.get_user_role_in_organization(existing, org)
    end

    for role <- [:user, :admin, :viewer] do
      @role role

      test "provision_user/2 without a role preserves an existing #{@role} and its publication permissions", %{
        organization: org
      } do
        default_role = if @role == :viewer, do: "user", else: "viewer"
        {:ok, org} = Accounts.update_organization(org, %{sso_default_role: default_role})
        existing = user_fixture()
        :ok = Accounts.add_user_to_organization(existing, org, role: @role)
        project = ProjectsFixtures.project_fixture(account: org.account)

        for _ <- 1..2 do
          assert {:ok, user} = SCIM.provision_user(org, %{user_name: existing.email})
          assert user.id == existing.id
          assert %{name: role} = Accounts.get_user_role_in_organization(user, org)
          assert role == Atom.to_string(@role)

          expected = if @role == :viewer, do: {:error, :forbidden}, else: :ok
          assert Authorization.authorize(:run_create, user, project) == expected
          assert Authorization.authorize(:build_create, user, project) == expected
        end

        refute_enqueued(worker: AttachmentNotifierWorker)
      end
    end

    test "provision_user/2 preserves an existing role when the supplied role is nil or unrecognized", %{
      organization: org
    } do
      {:ok, org} = Accounts.update_organization(org, %{sso_default_role: "viewer"})
      existing = user_fixture()
      :ok = Accounts.add_user_to_organization(existing, org, role: :admin)

      for role <- [nil, "Owner", :owner] do
        assert {:ok, _} = SCIM.provision_user(org, %{user_name: existing.email, role: role})
        assert %{name: "admin"} = Accounts.get_user_role_in_organization(existing, org)
      end
    end

    test "provision_user/2 honors an explicit downgrade of an existing admin", %{organization: org} do
      existing = user_fixture()
      :ok = Accounts.add_user_to_organization(existing, org, role: :admin)

      assert {:ok, _} = SCIM.provision_user(org, %{user_name: existing.email, role: :viewer})
      assert %{name: "viewer"} = Accounts.get_user_role_in_organization(existing, org)
    end

    test "provision_user/2 honors a recognized string role for an existing member", %{organization: org} do
      {:ok, org} = Accounts.update_organization(org, %{sso_default_role: "viewer"})
      existing = user_fixture()
      :ok = Accounts.add_user_to_organization(existing, org, role: :viewer)

      assert {:ok, _} = SCIM.provision_user(org, %{user_name: existing.email, role: "Users"})
      assert %{name: "user"} = Accounts.get_user_role_in_organization(existing, org)
    end

    test "provision_user/2 uses the enrollment default for new users with nil or unrecognized roles", %{
      organization: org
    } do
      {:ok, org} = Accounts.update_organization(org, %{sso_default_role: "viewer"})

      for role <- [nil, "Owner", :owner] do
        email = "new-#{System.unique_integer([:positive])}@scim-example.com"
        assert {:ok, user} = SCIM.provision_user(org, %{user_name: email, role: role})
        assert %{name: "viewer"} = Accounts.get_user_role_in_organization(user, org)
      end
    end

    test "provision_user/2 uses the enrollment default when attaching an existing non-member", %{
      organization: org
    } do
      {:ok, org} = Accounts.update_organization(org, %{sso_default_role: "viewer"})
      existing = user_fixture(email: "non-member-#{System.unique_integer([:positive])}@scim-example.com")

      assert {:ok, user} = SCIM.provision_user(org, %{user_name: existing.email})
      assert user.id == existing.id
      assert %{name: "viewer"} = Accounts.get_user_role_in_organization(user, org)

      assert_enqueued(
        worker: AttachmentNotifierWorker,
        args: %{"user_id" => existing.id, "organization_id" => org.id}
      )
    end

    test "provision_user/2 uses the enrollment default after deprovisioning instead of restoring old privileges", %{
      organization: org
    } do
      {:ok, org} = Accounts.update_organization(org, %{sso_default_role: "viewer"})
      {:ok, existing} = SCIM.provision_user(org, %{user_name: "returning@scim-example.com", role: :admin})
      assert {:ok, _} = SCIM.deactivate_user(org, existing.id)

      assert {:ok, user} = SCIM.provision_user(org, %{user_name: existing.email, active: true})
      assert user.id == existing.id
      assert %{name: "viewer"} = Accounts.get_user_role_in_organization(user, org)
    end

    test "provision_user/2 attaches an existing Tuist user to the organization", %{organization: org} do
      existing = user_fixture(email: "outsider@scim-example.com")
      refute Accounts.belongs_to_organization?(existing, org)

      assert {:ok, user} = SCIM.provision_user(org, %{user_name: "outsider@scim-example.com", role: :admin})
      assert user.id == existing.id
      assert is_nil(user.provisioned_by_organization_id)
      assert Accounts.belongs_to_organization?(user, org)
      assert %{name: "admin"} = Accounts.get_user_role_in_organization(user, org)

      assert_enqueued(
        worker: AttachmentNotifierWorker,
        args: %{"user_id" => existing.id, "organization_id" => org.id}
      )
    end

    test "provision_user/2 refuses an existing user the organization has no proof of, so its SSO can't lock them out",
         %{organization: org} do
      victim = user_fixture(email: "victim-#{System.unique_integer([:positive])}@elsewhere.test")

      # The victim's domain saved by another organization, but not verified.
      unverified =
        organization_fixture(
          sso_provider: :okta,
          sso_organization_id: "unverified-#{System.unique_integer([:positive])}.okta.test",
          sso_login_domain: "elsewhere.test",
          oauth2_client_id: "client",
          oauth2_client_secret: "secret"
        )

      for organization <- [org, unverified] do
        assert {:error, :email_taken} = SCIM.provision_user(organization, %{user_name: victim.email})
        assert {:error, :email_taken} = SCIM.provision_user(organization, %{user_name: victim.email, role: :admin})
        refute Accounts.belongs_to_organization?(victim, organization)
      end

      {:ok, _} = unverified |> Ecto.Changeset.change(sso_enforced: true) |> Tuist.Repo.update()
      assert Accounts.sso_requirement(victim, nil) == :ok
      refute_enqueued(worker: AttachmentNotifierWorker)
    end

    test "provision_user/2 re-attaches an account its own SCIM created only until the owner claims it" do
      org = organization_fixture()

      {:ok, user} =
        SCIM.provision_user(org, %{user_name: "returning-#{System.unique_integer([:positive])}@elsewhere.test"})

      {:ok, _} = SCIM.deactivate_user(org, user.id)
      assert {:ok, _} = SCIM.provision_user(org, %{user_name: user.email})
      assert Accounts.belongs_to_organization?(user, org)

      {:ok, _} = SCIM.deactivate_user(org, user.id)

      {:ok, _} =
        user |> Accounts.User.password_changeset(%{password: "StrongP@ssword!2034"}) |> Tuist.Repo.update()

      assert {:error, :email_taken} = SCIM.provision_user(org, %{user_name: user.email})
      refute Accounts.belongs_to_organization?(user, org)
    end

    test "provision_user/2 attaches an existing user who signed in through the organization's SSO" do
      domain = "workspace-#{System.unique_integer([:positive])}.test"
      org = organization_fixture(sso_provider: :google, sso_organization_id: domain)
      member = user_fixture(email: "contractor-#{System.unique_integer([:positive])}@personal.test")
      oauth2_identity_fixture(user: member, provider: :google, provider_organization_id: domain)

      assert {:ok, user} = SCIM.provision_user(org, %{user_name: member.email})
      assert user.id == member.id
      assert Accounts.belongs_to_organization?(member, org)
      assert_enqueued(worker: AttachmentNotifierWorker, args: %{user_id: member.id, organization_id: org.id})
    end

    test "provision_user/2 refuses to attach a user another organization provisioned, even in its own verified domain" do
      domain = "corp-#{System.unique_integer([:positive])}.test"
      other = organization_fixture()
      {:ok, outsider} = SCIM.provision_user(other, %{user_name: "outsider@#{domain}"})

      # Verifies the domain only after the other organization created the account.
      org = organization_fixture(sso_login_domain: domain, sso_login_domain_verified_at: ~U[2026-07-24 12:00:00Z])

      assert {:error, :email_taken} = SCIM.provision_user(org, %{user_name: outsider.email})
      refute Accounts.belongs_to_organization?(outsider, org)
      refute_enqueued(worker: AttachmentNotifierWorker)
    end

    test "provision_user/2 attaches a user when creation reports the email was taken after lookup", %{
      organization: org
    } do
      email = "race@scim-example.com"
      existing = user_fixture(email: email)
      miss_first_email_lookup(email)

      assert {:ok, user} = SCIM.provision_user(org, %{user_name: email})
      assert user.id == existing.id
      assert Accounts.belongs_to_organization?(user, org)
      assert_enqueued(worker: AttachmentNotifierWorker, args: %{user_id: existing.id, organization_id: org.id})
    end

    test "provision_user/2 refuses a user another organization provisioned concurrently", %{organization: org} do
      other = organization_fixture()
      email = "race-outsider-#{System.unique_integer([:positive])}@corp.test"
      {:ok, outsider} = SCIM.provision_user(other, %{user_name: email})
      miss_first_email_lookup(email)

      assert {:error, :email_taken} = SCIM.provision_user(org, %{user_name: email})
      refute Accounts.belongs_to_organization?(outsider, org)
      refute_enqueued(worker: AttachmentNotifierWorker)
    end

    test "provision_user/2 does not enqueue a notification when a brand-new user is created", %{organization: org} do
      assert {:ok, _user} = SCIM.provision_user(org, %{user_name: "fresh@scim-example.com"})

      refute_enqueued(worker: AttachmentNotifierWorker)
    end

    test "provision_user/2 does not re-notify an existing org member on idempotent calls", %{organization: org} do
      existing = user_fixture(email: "member@scim-example.com")
      :ok = Accounts.add_user_to_organization(existing, org, role: :user)

      assert {:ok, _} = SCIM.provision_user(org, %{user_name: "member@scim-example.com", role: :admin})

      refute_enqueued(worker: AttachmentNotifierWorker)
    end

    test "provision_user/2 with active: false does not add a brand-new user to the organization", %{organization: org} do
      assert {:ok, user} = SCIM.provision_user(org, %{user_name: "carol@scim-example.com", active: false})
      assert user.active == false
      assert Accounts.get_user_by_id(user.id).active == true
      refute Accounts.belongs_to_organization?(user, org)
    end

    test "provision_user/2 with active: false rejects an existing user who isn't a member of the org", %{
      organization: org
    } do
      _existing = user_fixture(email: "stranger@scim-example.com")

      # 201 + Location for a user we never attach would point at a SCIM
      # resource that immediately 404s on GET. Reject with 409 so the IdP
      # uses PATCH (the verb actually meant for deactivation) instead.
      assert {:error, :email_taken} =
               SCIM.provision_user(org, %{user_name: "stranger@scim-example.com", active: false})
    end

    test "provision_user/2 with active: false deactivates an existing member", %{organization: org} do
      existing = user_fixture(email: "leaving@scim-example.com")
      :ok = Accounts.add_user_to_organization(existing, org, role: :admin)

      assert {:ok, user} = SCIM.provision_user(org, %{user_name: "leaving@scim-example.com", active: false})
      assert user.active == false
      refute Accounts.belongs_to_organization?(existing, org)
    end

    test "list_users/2 paginates with a userName filter", %{organization: org} do
      {:ok, _} = SCIM.provision_user(org, %{user_name: "x@scim-example.com"})
      {:ok, _} = SCIM.provision_user(org, %{user_name: "y@scim-example.com"})

      assert {:ok, page} = SCIM.list_users(org)
      assert page.total >= 2
      assert length(page.users) == page.total
      assert "x@scim-example.com" in Enum.map(page.users, & &1.email)
      assert "y@scim-example.com" in Enum.map(page.users, & &1.email)

      assert {:ok, %{total: 1, users: [%{email: "x@scim-example.com"}]}} =
               SCIM.list_users(org, filter: %{attribute: "userName", op: :eq, value: "x@scim-example.com"})
    end

    test "list_users/2 rejects unsupported filter attributes", %{organization: org} do
      assert {:error, :unsupported_filter} =
               SCIM.list_users(org, filter: %{attribute: "displayName", op: :eq, value: "alice"})
    end

    test "patch_user/3 deactivates and removes role via replace active=false", %{organization: org} do
      {:ok, user} = SCIM.provision_user(org, %{user_name: "d@scim-example.com"})

      ops = [%{"op" => "replace", "path" => "active", "value" => false}]

      assert {:ok, updated} = SCIM.patch_user(org, user.id, ops)
      assert updated.active == false
      assert Accounts.get_user_by_id(user.id).active == true
      refute Accounts.belongs_to_organization?(user, org)
    end

    test "patch_user/3 deactivates and removes role via value-only replace (Azure-style)", %{organization: org} do
      {:ok, user} = SCIM.provision_user(org, %{user_name: "e@scim-example.com"})

      ops = [%{"op" => "Replace", "value" => %{"active" => false}}]

      assert {:ok, updated} = SCIM.patch_user(org, user.id, ops)
      assert updated.active == false
      assert Accounts.get_user_by_id(user.id).active == true
      refute Accounts.belongs_to_organization?(user, org)
    end

    test "patch_user/3 deactivates when Entra ID sends active as a string", %{organization: org} do
      {:ok, user} = SCIM.provision_user(org, %{user_name: "entra-leaver@scim-example.com"})

      ops = [%{"op" => "Replace", "path" => "active", "value" => "False"}]

      assert {:ok, updated} = SCIM.patch_user(org, user.id, ops)
      assert updated.active == false
      refute Accounts.belongs_to_organization?(user, org)
    end

    test "patch_user/3 applies an app role Entra ID sends as a JSON-encoded assignment", %{organization: org} do
      {:ok, user} = SCIM.provision_user(org, %{user_name: "entra-admin@scim-example.com"})

      ops = [
        %{
          "op" => "Add",
          "path" => "roles",
          "value" => [
            %{"value" => ~s({"id":"06b07648-ecfe-589f-9d2f-6325724a46ee","value":"Admin","displayName":"Admin"})}
          ]
        }
      ]

      assert {:ok, _updated} = SCIM.patch_user(org, user.id, ops)
      assert %{name: "admin"} = Accounts.get_user_role_in_organization(user, org)
    end

    test "patch_user/3 applies the most privileged role when the identity provider sends several", %{
      organization: org
    } do
      {:ok, user} = SCIM.provision_user(org, %{user_name: "entra-multi-role@scim-example.com"})

      ops = [
        %{
          "op" => "replace",
          "path" => "roles",
          "value" => [%{"value" => "Viewer"}, %{"value" => "Admin"}, %{"value" => "User"}]
        }
      ]

      assert {:ok, _updated} = SCIM.patch_user(org, user.id, ops)
      assert %{name: "admin"} = Accounts.get_user_role_in_organization(user, org)
    end

    test "patch_user/3 applies the most privileged of several JSON-encoded app role assignments", %{organization: org} do
      {:ok, user} = SCIM.provision_user(org, %{user_name: "entra-multi-assignment@scim-example.com"})

      ops = [
        %{
          "op" => "Add",
          "path" => "roles",
          "value" => [
            %{"value" => ~s({"id":"18d14569-c3bd-439b-9a66-3a2aee01d14f","value":"Viewer","displayName":"Viewer"})},
            %{"value" => ~s({"id":"06b07648-ecfe-589f-9d2f-6325724a46ee","value":"Admin","displayName":"Admin"})}
          ]
        }
      ]

      assert {:ok, _updated} = SCIM.patch_user(org, user.id, ops)
      assert %{name: "admin"} = Accounts.get_user_role_in_organization(user, org)
    end

    test "patch_user/3 ignores unrecognized roles when picking the most privileged one", %{organization: org} do
      {:ok, user} = SCIM.provision_user(org, %{user_name: "entra-unknown-role@scim-example.com", role: :viewer})

      ops = [
        %{
          "op" => "replace",
          "path" => "roles",
          "value" => [%{"value" => "Owner"}, %{"value" => "User"}]
        }
      ]

      assert {:ok, _updated} = SCIM.patch_user(org, user.id, ops)
      assert %{name: "user"} = Accounts.get_user_role_in_organization(user, org)
    end

    test "patch_user/3 keeps the current role when no sent role is recognized", %{organization: org} do
      {:ok, user} = SCIM.provision_user(org, %{user_name: "entra-no-known-role@scim-example.com", role: :admin})

      ops = [
        %{
          "op" => "replace",
          "path" => "roles",
          "value" => [%{"value" => "Owner"}, %{"value" => "Billing"}]
        }
      ]

      assert {:ok, _updated} = SCIM.patch_user(org, user.id, ops)
      assert %{name: "admin"} = Accounts.get_user_role_in_organization(user, org)
    end

    test "patch_user/3 returns a changeset when an email update conflicts", %{organization: org} do
      {:ok, user} = SCIM.provision_user(org, %{user_name: "rename@scim-example.com"})
      _taken = user_fixture(email: "taken-rename@scim-example.com")

      ops = [%{"op" => "replace", "path" => "userName", "value" => "taken-rename@scim-example.com"}]

      assert {:error, %Ecto.Changeset{}} = SCIM.patch_user(org, user.id, ops)
    end

    test "deactivate_user/2 returns inactive and removes role without flipping the global user flag", %{organization: org} do
      {:ok, user} = SCIM.provision_user(org, %{user_name: "f@scim-example.com"})

      assert {:ok, deactivated} = SCIM.deactivate_user(org, user.id)
      assert deactivated.active == false
      assert Accounts.get_user_by_id(user.id).active == true

      refute Accounts.belongs_to_organization?(user, org)
    end

    test "deprovisioning an SSO-linked user ends their membership and unlinks the organization's identity" do
      # Automatic enrollment counts anyone with the organization's SSO identity
      # as a member, so deprovisioning only revokes access once it is unlinked.
      org =
        organization_fixture(
          sso_provider: :google,
          sso_organization_id: "sso-deactivate-#{System.unique_integer([:positive])}.com",
          sso_automatic_enrollment: true
        )

      {:ok, user} = SCIM.provision_user(org, %{user_name: "sso-deactivate@sso-corp.test"})

      link_identity = fn ->
        oauth2_identity_fixture(user: user, provider: :google, provider_organization_id: org.sso_organization_id)
      end

      link_identity.()
      assert {:ok, deactivated} = SCIM.deactivate_user(org, user.id)
      assert deactivated.active == false
      assert Accounts.get_user_by_id(user.id).active == true
      assert Accounts.get_user_role_in_organization(user, org) == nil
      refute Accounts.belongs_to_sso_organization?(user, org)
      refute Accounts.belongs_to_organization?(user, org)

      # The identity provider can reactivate the account it still manages.
      assert {:ok, _} = SCIM.provision_user(org, %{user_name: user.email, active: true})
      assert Accounts.belongs_to_organization?(user, org)

      link_identity.()

      assert {:ok, %{active: false}} =
               SCIM.patch_user(org, user.id, [%{"op" => "replace", "path" => "active", "value" => false}])

      refute Accounts.belongs_to_sso_organization?(user, org)
      refute Accounts.belongs_to_organization?(user, org)

      {:ok, _} = SCIM.provision_user(org, %{user_name: user.email, active: true})
      link_identity.()
      assert {:ok, %{active: false}} = SCIM.provision_user(org, %{user_name: user.email, active: false})
      refute Accounts.belongs_to_sso_organization?(user, org)
      refute Accounts.belongs_to_organization?(user, org)
    end

    test "deprovisioning in the same request as a rename still ends the membership" do
      domain = "rename-#{System.unique_integer([:positive])}.test"

      org =
        organization_fixture(
          sso_provider: :okta,
          sso_organization_id: "rename-#{System.unique_integer([:positive])}.okta.test",
          oauth2_client_id: "client",
          oauth2_client_secret: "secret",
          sso_login_domain: domain,
          sso_login_domain_verified_at: ~U[2026-07-24 12:00:00Z],
          sso_automatic_enrollment: true
        )

      {:ok, user} = SCIM.provision_user(org, %{user_name: "contractor@#{domain}"})
      oauth2_identity_fixture(user: user, provider: :okta, provider_organization_id: org.sso_organization_id)

      {:ok, user} =
        SCIM.patch_user(org, user.id, [%{"op" => "replace", "path" => "userName", "value" => "old@#{domain}"}])

      ops = [
        %{"op" => "replace", "path" => "userName", "value" => "new@#{domain}"},
        %{"op" => "replace", "path" => "active", "value" => false}
      ]

      assert {:ok, %{active: false, email: "new@" <> _}} = SCIM.patch_user(org, user.id, ops)
      refute Accounts.belongs_to_sso_organization?(user, org)
      refute Accounts.belongs_to_organization?(Accounts.get_user_by_id(user.id), org)
    end

    test "automatic enrollment turned on after deprovisioning doesn't re-admit the user until an explicit grant" do
      domain = "sso-later-#{System.unique_integer([:positive])}.test"
      org = organization_fixture(sso_provider: :google, sso_organization_id: domain)

      sign_in = fn ->
        Accounts.find_or_create_user_from_oauth2(%{
          provider: :google,
          uid: "later-uid",
          info: %{email: "later@#{domain}"},
          extra: %{raw_info: %{user: %{"hd" => domain}}}
        })
      end

      user = sign_in.()
      assert {:ok, _} = SCIM.provision_user(org, %{user_name: user.email})
      assert {:ok, _} = SCIM.deactivate_user(org, user.id)

      {:ok, org} = org |> Ecto.Changeset.change(sso_automatic_enrollment: true) |> Tuist.Repo.update()

      assert Accounts.belongs_to_sso_organization?(user, org)
      refute Accounts.sso_automatically_enrolls?(org, user)
      refute Accounts.belongs_to_organization?(user, org)
      refute user.id in Enum.map(Accounts.get_organization_members(org, :user), & &1.id)
      assert Accounts.assign_existing_sso_users_to_organization(org, :google, domain) == 0
      sign_in.()
      assert Accounts.get_user_role_in_organization(user, org) == nil
      refute Accounts.belongs_to_organization?(user, org)

      # The identity provider adding them back clears the marker.
      assert {:ok, _} = SCIM.provision_user(org, %{user_name: user.email})
      assert Accounts.belongs_to_organization?(user, org)
      assert Accounts.sso_automatically_enrolls?(org, user)
    end

    test "signing in through SSO again doesn't re-enroll a user SCIM deprovisioned" do
      domain = "sso-relink-#{System.unique_integer([:positive])}.test"
      org = organization_fixture(sso_provider: :google, sso_organization_id: domain, sso_automatic_enrollment: true)

      sign_in = fn ->
        Accounts.find_or_create_user_from_oauth2(%{
          provider: :google,
          uid: "relink-uid",
          info: %{email: "relink@#{domain}"},
          extra: %{raw_info: %{user: %{"hd" => domain}}}
        })
      end

      user = sign_in.()
      assert Accounts.belongs_to_organization?(user, org)
      assert {:ok, _} = SCIM.provision_user(org, %{user_name: user.email})
      assert {:ok, _} = SCIM.deactivate_user(org, user.id)
      refute Accounts.belongs_to_sso_organization?(user, org)
      # Proves the mailbox, which lets a Google sign-in link to the account again.
      oauth2_identity_fixture(user: user, provider: :github)

      # Relinks the identity, which used to enroll them again.
      assert sign_in.().id == user.id
      assert Accounts.belongs_to_sso_organization?(user, org)
      assert Accounts.get_user_role_in_organization(user, org) == nil
      refute Accounts.belongs_to_organization?(user, org)

      # An explicit grant still adds them and clears the marker.
      :ok = Accounts.add_user_to_organization(user, org, role: :viewer)
      assert Accounts.sso_automatically_enrolls?(org, user)
    end

    test "deprovisioning keeps the SSO identity that lets the identity provider re-attach a pre-existing user" do
      # Without automatic enrollment the identity grants no membership; it is
      # the proof that lets SCIM attach a user who existed before it.
      org =
        organization_fixture(
          sso_provider: :google,
          sso_organization_id: "sso-keep-#{System.unique_integer([:positive])}.com"
        )

      user = user_fixture(email: "keep-#{System.unique_integer([:positive])}@personal.test")
      oauth2_identity_fixture(user: user, provider: :google, provider_organization_id: org.sso_organization_id)

      assert {:ok, _} = SCIM.provision_user(org, %{user_name: user.email})
      assert {:ok, _} = SCIM.deactivate_user(org, user.id)
      refute Accounts.belongs_to_organization?(user, org)
      assert Accounts.belongs_to_sso_organization?(user, org)

      assert {:ok, _} = SCIM.provision_user(org, %{user_name: user.email, active: true})
      assert Accounts.belongs_to_organization?(user, org)
    end

    test "get_user/2 returns not_found for a non-member", %{organization: org} do
      stranger = user_fixture()
      assert {:error, :not_found} = SCIM.get_user(org, stranger.id)
    end

    test "get_user/2 returns not_found for a non-integer id", %{organization: org} do
      assert {:error, :not_found} = SCIM.get_user(org, "not-an-id")
    end
  end

  describe "accounts claimed by their owner" do
    setup do
      stub(Environment, :tuist_hosted?, fn -> true end)
      stub(Environment, :skip_email_confirmation?, fn -> false end)

      organization =
        organization_fixture(
          sso_provider: :okta,
          sso_organization_id: "https://idp.scim-claims.example",
          oauth2_client_id: "client",
          oauth2_client_secret: "secret",
          oauth2_authorize_url: "https://idp.scim-claims.example/authorize",
          oauth2_token_url: "https://idp.scim-claims.example/token",
          oauth2_user_info_url: "https://idp.scim-claims.example/userinfo"
        )

      {:ok, user} = SCIM.provision_user(organization, %{user_name: "owner@scim-elsewhere.example"})

      identity = %{
        provider: :okta,
        id_in_provider: "early-subject",
        provider_organization_id: organization.sso_organization_id,
        organization_id: organization.id
      }

      %{organization: organization, user: Repo.reload!(user), identity: identity}
    end

    test "are claimed once other people belong to their own organization", %{organization: organization, user: user} do
      user = Repo.preload(user, :account)
      {:ok, own} = Accounts.get_organization_by_id(user.account.organization_id)
      assert SCIM.managed_only_by?(user, organization)

      Accounts.add_user_to_organization(user_fixture(), own)
      refute SCIM.managed_only_by?(user, organization)
    end

    test "aren't attached again by an identity the organization linked before the claim", %{
      organization: organization,
      user: user,
      identity: identity
    } do
      {:ok, _} = Accounts.link_oauth_identity_by_email(user, identity)
      {:ok, _} = SCIM.deactivate_user(organization, user.id)
      {:ok, _} = Accounts.link_oauth_identity_by_email(user, %{provider: :github, id_in_provider: "owner"})

      assert {:error, :email_taken} = SCIM.provision_user(organization, %{user_name: user.email})
      refute Accounts.belongs_to_organization?(user, organization)
    end

    test "stay claimed after the identity that proved the address is unlinked", %{
      organization: organization,
      user: user
    } do
      {:ok, _} = SCIM.deactivate_user(organization, user.id)

      {:ok, _} =
        Accounts.link_oauth_identity_by_email(user, %{
          provider: :google,
          id_in_provider: "owner",
          provider_organization_id: "scim-elsewhere.example"
        })

      # Leaving a Google organization unlinks the member's Google identity.
      employer = organization_fixture(sso_provider: :google, sso_organization_id: "scim-elsewhere.example")
      :ok = Accounts.add_user_to_organization(user, employer)
      :ok = Accounts.remove_user_from_organization(user, employer)

      assert {:error, :not_found} = Accounts.get_oauth2_identity(:google, "owner")
      refute SCIM.managed_only_by?(Repo.reload!(user), organization)
      assert {:error, :email_taken} = SCIM.provision_user(organization, %{user_name: user.email})

      # Switching to a Google domain of its own doesn't make the proof its own.
      organization =
        organization
        |> Ecto.Changeset.change(sso_provider: :google, sso_organization_id: "scim-attacker.example")
        |> Repo.update!()

      assert {:error, :email_taken} = SCIM.provision_user(organization, %{user_name: user.email})
    end

    test "stay managed by a Google organization whose own provider proved the address" do
      organization =
        organization_fixture(
          sso_provider: :google,
          sso_organization_id: "scim-google.example",
          sso_automatic_enrollment: true
        )

      {:ok, user} = SCIM.provision_user(organization, %{user_name: "employee@scim-google.example"})

      sign_in = fn ->
        {:ok, _} =
          Accounts.link_oauth_identity_by_email(Repo.reload!(user), %{
            provider: :google,
            id_in_provider: "employee",
            provider_organization_id: "scim-google.example"
          })
      end

      sign_in.()
      assert Repo.reload!(user).email_verified_at
      # Deprovisioning unlinks the identity; the organization can still add them back.
      {:ok, _} = SCIM.deactivate_user(organization, user.id)
      assert {:ok, _} = SCIM.provision_user(organization, %{user_name: user.email})
      sign_in.()

      rename = fn organization ->
        SCIM.replace_user(organization, user.id, %{user_name: "renamed@scim-google.example"})
      end

      # The Workspace domain is only a label an administrator typed, and a
      # colleague of theirs may own the account, so a rename takes DNS proof.
      assert {:error, :email_outside_login_domain} = rename.(organization)
      refute SCIM.managed_only_by?(Repo.reload!(user), organization)
      verified = [sso_login_domain_verified_at: ~U[2026-07-24 12:00:00Z]]

      elsewhere = organization |> Ecto.Changeset.change([sso_login_domain: "other.example"] ++ verified) |> Repo.update!()
      assert {:error, :email_outside_login_domain} = rename.(elsewhere)
      refute SCIM.managed_only_by?(Repo.reload!(user), elsewhere)

      proven = elsewhere |> Ecto.Changeset.change([sso_login_domain: "scim-google.example"] ++ verified) |> Repo.update!()
      assert {:ok, %{email: "renamed@scim-google.example"}} = rename.(proven)
    end

    test "are renamed only from and to the organization's trusted login domain, whether or not they signed in", %{
      organization: organization
    } do
      domain = "scim-trusted.example"
      verified_at = ~U[2026-07-24 12:00:00Z]
      never_signed_in = &elem(SCIM.provision_user(organization, %{user_name: &1}), 1)
      rename = fn organization, user, email -> SCIM.replace_user(organization, user.id, %{user_name: email}) end

      trust = fn domain, verified_at ->
        organization
        |> Ecto.Changeset.change(sso_login_domain: domain, sso_login_domain_verified_at: verified_at)
        |> Repo.update!()
      end

      inside = never_signed_in.("inside@#{domain}")
      outside = never_signed_in.("outside@scim-contractor.example")

      for untrusted <- [organization, trust.(domain, nil), trust.("scim-other.example", verified_at)] do
        assert {:error, :email_outside_login_domain} = rename.(untrusted, inside, "new@#{domain}")
      end

      trusted = trust.(domain, verified_at)
      assert {:error, :email_outside_login_domain} = rename.(trusted, outside, "new@#{domain}")
      assert {:error, :email_outside_login_domain} = rename.(trusted, inside, "new@scim-contractor.example")
      assert {:error, :email_outside_login_domain} = rename.(trusted, inside, "new@sub.#{domain}")
      assert Repo.reload!(inside).email == "inside@#{domain}"
      assert {:ok, %{email: "new@" <> ^domain}} = rename.(trusted, inside, "New@SCIM-Trusted.example")
    end

    test "are renamed on a self-hosted instance within the saved login domain, until another organization verifies it", %{
      organization: organization
    } do
      stub(Environment, :tuist_hosted?, fn -> false end)
      stub(Environment, :sso_require_login_domain_verification?, fn -> false end)
      domain = "scim-instance.example"
      organization = organization |> Ecto.Changeset.change(sso_login_domain: domain) |> Repo.update!()
      {:ok, user} = SCIM.provision_user(organization, %{user_name: "before@#{domain}"})
      rename = &SCIM.replace_user(organization, user.id, %{user_name: "#{&1}@#{domain}"})

      assert {:ok, %{email: "after@" <> _}} = rename.("after")
      organization_fixture(sso_login_domain: domain, sso_login_domain_verified_at: ~U[2026-07-24 12:00:00Z])
      assert {:error, :reserved_email} = rename.("later")
    end

    test "stay managed while the organization's own identity is linked", %{
      organization: organization,
      user: user,
      identity: identity
    } do
      {:ok, _} = Accounts.link_oauth_identity_by_email(user, identity)
      Accounts.touch_last_sign_in(user)
      {:ok, _} = SCIM.deactivate_user(organization, user.id)
      assert {:ok, _} = SCIM.provision_user(organization, %{user_name: user.email})
      assert SCIM.managed_only_by?(Repo.reload!(user), organization)
    end

    test "can't be renamed by an unverified Google organization they signed in to before proofs were recorded" do
      organization = organization_fixture(sso_provider: :google, sso_organization_id: "scim-legacy.example")
      {:ok, user} = SCIM.provision_user(organization, %{user_name: "employee@scim-legacy.example"})
      oauth2_identity_fixture(user: user, provider: :google, provider_organization_id: "scim-legacy.example")
      refute Repo.reload!(user).email_verified_at

      rename = fn -> SCIM.replace_user(organization, user.id, %{user_name: "admin@scim-legacy.example"}) end
      assert {:error, :email_outside_login_domain} = rename.()
      refute SCIM.managed_only_by?(Repo.reload!(user), organization)

      # Removing them unlinks the identity, and SCIM can add them back.
      Accounts.touch_last_sign_in(user)
      :ok = Accounts.remove_user_from_organization(user, organization)
      refute Accounts.belongs_to_sso_organization?(user, organization)
      {:ok, _} = SCIM.provision_user(organization, %{user_name: user.email})
      assert {:error, :email_outside_login_domain} = rename.()
      refute SCIM.managed_only_by?(Repo.reload!(user), organization)

      # Nor does replacing the provider make them the organization's to rename or link.
      for {provider, issuer} <- [{nil, nil}, {:oauth2, "https://idp.scim-legacy.example"}] do
        switched =
          organization |> Ecto.Changeset.change(sso_provider: provider, sso_organization_id: issuer) |> Repo.update!()

        refute SCIM.managed_only_by?(Repo.reload!(user), switched)

        assert {:error, :email_outside_login_domain} =
                 SCIM.replace_user(switched, user.id, %{user_name: "admin@scim-legacy.example"})
      end
    end

    for claim <- ["sign-in", "reset", "emailed code"] do
      test "leave the organization that created them on a #{claim}, until they accept an invitation", %{
        organization: organization,
        user: user
      } do
        assert Accounts.belongs_to_organization?(user, organization)
        claim(user, unquote(claim))

        refute Accounts.belongs_to_organization?(user, organization)
        assert {:error, :not_found} = SCIM.get_user(organization, user.id)
        assert {:error, :email_taken} = SCIM.provision_user(organization, %{user_name: user.email})

        assert %{source: :account_claim, previous_role: "user", actor_user_id: actor_id} =
                 Repo.get_by!(OrganizationRoleEvent, member_user_id: user.id, event_type: :member_removed)

        assert actor_id == user.id

        # What the owner agrees to afterwards outlasts their later proofs.
        :ok = Accounts.add_user_to_organization(user, organization, source: :invitation)
        claim(Repo.reload!(user), "reset")
        assert Accounts.belongs_to_organization?(user, organization)
      end

      test "stay in the organization on a #{claim} when it verified their domain", %{
        organization: organization,
        user: user
      } do
        organization
        |> Ecto.Changeset.change(
          sso_login_domain: "scim-elsewhere.example",
          sso_login_domain_verified_at: ~U[2026-07-24 12:00:00Z]
        )
        |> Repo.update!()

        claim(user, unquote(claim))
        assert Accounts.belongs_to_organization?(user, organization)
      end
    end

    test "keep their other memberships when they leave the organization that created them", %{
      organization: organization,
      user: user
    } do
      other = organization_fixture()
      :ok = Accounts.add_user_to_organization(user, other)

      claim(user, "reset")
      refute Accounts.belongs_to_organization?(user, organization)
      assert Accounts.belongs_to_organization?(user, other)
    end

    test "stay in the organization while they are its only member", %{organization: organization, user: user} do
      for member <- Accounts.get_organization_members(organization, :admin) do
        {:ok, _} = SCIM.deactivate_user(organization, member.id)
      end

      claim(user, "reset")
      assert Accounts.belongs_to_organization?(user, organization)
    end

    test "leave the organization even after SCIM made them its only admin", %{organization: organization, user: user} do
      {:ok, _} =
        SCIM.patch_group(organization, "admins", [
          %{"op" => "replace", "path" => "members", "value" => [%{"value" => to_string(user.id)}]}
        ])

      assert [%{id: id}] = Accounts.get_organization_members(organization, :admin)
      assert id == user.id

      claim(user, "reset")
      refute Accounts.belongs_to_organization?(user, organization)
    end

    test "can't be put back in the organization by an invitation page opened before the claim", %{
      organization: organization,
      user: user
    } do
      [inviter | _] = Accounts.get_organization_members(organization, :admin)
      stub(Environment, :mailing_from_address, fn -> "noreply@tuist.dev" end)

      {:ok, invitation} =
        Accounts.invite_user_to_organization(user.email, %{inviter: inviter, to: organization, url: & &1})

      claim(user, "reset")
      accept = &Accounts.accept_invitation(%{invitation: invitation, invitee: &1, organization: organization})
      assert {:error, :credentials_revoked} = accept.(user)
      refute Accounts.belongs_to_organization?(user, organization)

      assert {:ok, _} = accept.(Repo.reload!(user))
      assert Accounts.belongs_to_organization?(user, organization)
    end

    test "stay in an invitation-only Google organization when they first sign in through its own Workspace" do
      organization =
        organization_fixture(
          sso_provider: :google,
          sso_organization_id: "scim-workspace.example",
          sso_automatic_enrollment: false
        )

      for {name, workspace, member?} <- [
            {"employee", "scim-workspace.example", true},
            {"stranger", "scim-other.example", false},
            {"personal", nil, false}
          ] do
        {:ok, user} = SCIM.provision_user(organization, %{user_name: "#{name}@scim-workspace.example"})

        {:ok, _} =
          Accounts.link_oauth_identity_by_email(Repo.reload!(user), %{
            provider: :google,
            id_in_provider: name,
            provider_organization_id: workspace
          })

        assert Accounts.belongs_to_organization?(user, organization) == member?
      end
    end

    test "with a personal Google account aren't managed by a Google organization without a domain", %{
      organization: organization,
      user: user
    } do
      {:ok, _} =
        Accounts.link_oauth_identity_by_email(user, %{
          provider: :google,
          id_in_provider: "personal",
          provider_organization_id: nil
        })

      # As for someone who claimed the account before proofs were recorded.
      user |> Repo.reload!() |> Ecto.Changeset.change(email_verified_at: nil) |> Repo.update!()

      organization =
        organization |> Ecto.Changeset.change(sso_provider: :google, sso_organization_id: nil) |> Repo.update!()

      :ok = Accounts.add_user_to_organization(user, organization)

      refute SCIM.managed_only_by?(Repo.reload!(user), organization)
    end

    test "refuse a link the organization's provider started before the claim", %{user: user, identity: identity} do
      {token, user_token} = UserToken.build_email_token(user, "reset_password")
      Repo.insert!(user_token)
      {:ok, _} = Accounts.reset_user_password(token, %{"password" => "owner StrongP@ss 2038"})

      assert {:error, :email_changed} = Accounts.link_oauth_identity_by_email(user, identity)

      assert {:error, :not_found} =
               Accounts.get_oauth2_identity(:okta, "early-subject", identity.provider_organization_id)
    end

    test "can be attached and linked again while nobody claimed them", %{
      organization: organization,
      user: user,
      identity: identity
    } do
      {:ok, _} = SCIM.deactivate_user(organization, user.id)

      assert {:ok, %{id: id}} = SCIM.provision_user(organization, %{user_name: user.email})
      assert id == user.id
      assert Accounts.belongs_to_organization?(user, organization)
      assert {:ok, _} = Accounts.link_oauth_identity_by_email(user, identity)
    end
  end

  describe "groups" do
    setup do
      organization = organization_fixture()
      {:ok, admin} = SCIM.provision_user(organization, %{user_name: "g-admin@scim-example.com", role: :admin})
      {:ok, regular} = SCIM.provision_user(organization, %{user_name: "g-user@scim-example.com", role: :user})
      %{organization: organization, admin: admin, regular: regular}
    end

    test "provision_user/2 without a role uses the organization's enrollment role", %{
      organization: org
    } do
      # Given — the identity provider says nothing about the role.
      {:ok, org} = Accounts.update_organization(org, %{sso_default_role: "viewer"})

      # When
      {:ok, user} = SCIM.provision_user(org, %{user_name: "g-default@scim-example.com"})

      # Then
      assert %{name: "viewer"} = Accounts.get_user_role_in_organization(user, org)
    end

    test "provision_user/2 lets the identity provider override the enrollment role", %{
      organization: org
    } do
      # Given
      {:ok, org} = Accounts.update_organization(org, %{sso_default_role: "viewer"})

      # When — a named role is an instruction, not a default.
      {:ok, user} = SCIM.provision_user(org, %{user_name: "g-named@scim-example.com", role: :admin})

      # Then
      assert %{name: "admin"} = Accounts.get_user_role_in_organization(user, org)
    end

    test "provision_user/2 accepts the viewer role", %{organization: org} do
      # When
      {:ok, viewer} = SCIM.provision_user(org, %{user_name: "g-viewer@scim-example.com", role: :viewer})

      # Then
      assert %{name: "viewer"} = Accounts.get_user_role_in_organization(viewer, org)
    end

    test "list_groups/1 returns one synthetic group per role", %{organization: org} do
      assert [
               %{id: "admins", display_name: "Tuist Admins", members: admins},
               %{id: "users", display_name: "Tuist Users", members: users},
               %{id: "viewers", display_name: "Tuist Viewers", members: viewers}
             ] = SCIM.list_groups(org)

      assert [_ | _] = admins
      assert [_ | _] = users
      assert viewers == []
    end

    test "patch_group/3 add op on the viewers group makes a member read-only", %{
      organization: org,
      regular: regular
    } do
      ops = [%{"op" => "add", "value" => [%{"value" => to_string(regular.id)}]}]

      {:ok, group} = SCIM.patch_group(org, "viewers", ops)

      assert group.id == "viewers"
      assert %{name: "viewer"} = Accounts.get_user_role_in_organization(regular, org)
      assert Accounts.organization_viewer?(regular, org)
      refute Accounts.organization_user?(regular, org)
    end

    test "patch_group/3 add op promotes a user", %{organization: org, regular: regular} do
      ops = [%{"op" => "add", "value" => [%{"value" => to_string(regular.id)}]}]

      {:ok, _} = SCIM.patch_group(org, "admins", ops)
      assert %{name: "admin"} = Accounts.get_user_role_in_organization(regular, org)
    end

    test "patch_group/3 add op ignores users outside the organization", %{organization: org} do
      outsider = user_fixture()
      ops = [%{"op" => "add", "value" => [%{"value" => to_string(outsider.id)}]}]

      {:ok, _} = SCIM.patch_group(org, "admins", ops)
      refute Accounts.belongs_to_organization?(outsider, org)
    end

    test "patch_group/3 remove op via Okta-style path filter demotes the member to the enrollment role", %{
      organization: org,
      admin: admin
    } do
      ops = [%{"op" => "remove", "path" => ~s(members[value eq "#{admin.id}"])}]

      {:ok, _} = SCIM.patch_group(org, "admins", ops)

      assert %{name: "user"} = Accounts.get_user_role_in_organization(admin, org)
      assert Accounts.belongs_to_organization?(admin, org)
    end

    test "patch_group/3 remove op demotes to a viewer enrollment role", %{organization: org, admin: admin} do
      {:ok, org} = Accounts.update_organization(org, %{sso_default_role: "viewer"})
      ops = [%{"op" => "remove", "path" => ~s(members[value eq "#{admin.id}"])}]

      {:ok, _} = SCIM.patch_group(org, "admins", ops)

      assert %{name: "viewer"} = Accounts.get_user_role_in_organization(admin, org)
    end

    test "patch_group/3 moves a member when the remove arrives before the add", %{organization: org, admin: admin} do
      remove_ops = [%{"op" => "remove", "path" => ~s(members[value eq "#{admin.id}"])}]
      add_ops = [%{"op" => "add", "path" => "members", "value" => [%{"value" => to_string(admin.id)}]}]

      {:ok, _} = SCIM.patch_group(org, "admins", remove_ops)
      {:ok, _} = SCIM.patch_group(org, "viewers", add_ops)

      assert %{name: "viewer"} = Accounts.get_user_role_in_organization(admin, org)
    end

    test "patch_group/3 moves a member when the add arrives before the remove", %{organization: org, admin: admin} do
      add_ops = [%{"op" => "add", "path" => "members", "value" => [%{"value" => to_string(admin.id)}]}]
      remove_ops = [%{"op" => "remove", "path" => ~s(members[value eq "#{admin.id}"])}]

      {:ok, _} = SCIM.patch_group(org, "viewers", add_ops)
      {:ok, _} = SCIM.patch_group(org, "admins", remove_ops)

      assert %{name: "viewer"} = Accounts.get_user_role_in_organization(admin, org)
    end

    test "patch_group/3 replace op demotes only the members left out", %{organization: org, admin: admin} do
      {:ok, kept} = SCIM.provision_user(org, %{user_name: "g-kept@scim-example.com", role: :admin})
      ops = [%{"op" => "replace", "path" => "members", "value" => [%{"value" => to_string(kept.id)}]}]

      {:ok, _} = SCIM.patch_group(org, "admins", ops)

      assert %{name: "user"} = Accounts.get_user_role_in_organization(admin, org)
      assert %{name: "admin"} = Accounts.get_user_role_in_organization(kept, org)
    end

    test "patch_group/3 ignores an Okta group rename on the admins group", %{organization: org, admin: admin} do
      ops = [%{"op" => "replace", "value" => %{"id" => "admins", "displayName" => "Engineering"}}]

      {:ok, group} = SCIM.patch_group(org, "admins", ops)

      assert %{name: "admin"} = Accounts.get_user_role_in_organization(admin, org)
      assert [_ | _] = group.members
    end

    test "patch_group/3 ignores an Okta group rename on the viewers group", %{organization: org} do
      {:ok, viewer} = SCIM.provision_user(org, %{user_name: "g-viewer@scim-example.com", role: :viewer})
      ops = [%{"op" => "replace", "value" => %{"id" => "viewers", "displayName" => "Contractors"}}]

      {:ok, _} = SCIM.patch_group(org, "viewers", ops)

      assert %{name: "viewer"} = Accounts.get_user_role_in_organization(viewer, org)
    end

    test "patch_group/3 path-less replace with a members value keeps the listed members", %{
      organization: org,
      admin: admin
    } do
      {:ok, demoted} = SCIM.provision_user(org, %{user_name: "g-demoted@scim-example.com", role: :admin})

      ops = [
        %{
          "op" => "replace",
          "value" => %{"displayName" => "Engineering", "members" => [%{"value" => to_string(admin.id)}]}
        }
      ]

      {:ok, _} = SCIM.patch_group(org, "admins", ops)

      assert %{name: "admin"} = Accounts.get_user_role_in_organization(admin, org)
      assert %{name: "user"} = Accounts.get_user_role_in_organization(demoted, org)
    end
  end

  defp resolve({:ok, org, token}, expected) do
    if org.id == expected.id, do: {:ok, expected, token}, else: {:error, :mismatch}
  end

  defp resolve(other, _), do: other

  # Simulates another request creating the user right after SCIM's first
  # lookup: that lookup misses, and later ones read the committed row.
  defp miss_first_email_lookup(email) do
    expect(Accounts, :get_user_by_email, fn ^email -> {:error, :not_found} end)
    expect(Accounts, :get_user_by_email, fn ^email -> Mimic.call_original(Accounts, :get_user_by_email, [email]) end)
  end

  defp claim(user, "sign-in") do
    {:ok, _} = Accounts.link_oauth_identity_by_email(user, %{provider: :github, id_in_provider: "owner-#{user.id}"})
  end

  defp claim(user, "emailed code"), do: {:ok, _} = Accounts.record_mailbox_proof(user)

  defp claim(user, "reset") do
    {token, user_token} = UserToken.build_email_token(user, "reset_password")
    Repo.insert!(user_token)
    {:ok, _} = Accounts.reset_user_password(token, %{"password" => "owner StrongP@ss 2038"})
  end
end
