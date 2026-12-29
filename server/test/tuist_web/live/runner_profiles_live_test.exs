defmodule TuistWeb.RunnerProfilesLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: false
  use TuistTestSupport.Cases.LiveCase
  use Mimic

  import Phoenix.LiveViewTest

  alias Tuist.Runners.Catalog
  alias Tuist.Runners.Profile
  alias Tuist.Runners.Profiles
  alias TuistTestSupport.Fixtures.AccountsFixtures

  @catalog [
    %{vcpus: 1, memory_gb: 2, key: "1vcpu-2gb", default?: false, pool_dispatch_label: ""},
    %{vcpus: 4, memory_gb: 16, key: "4vcpu-16gb", default?: true, pool_dispatch_label: ""},
    %{vcpus: 8, memory_gb: 32, key: "8vcpu-32gb", default?: false, pool_dispatch_label: ""}
  ]

  setup %{conn: conn} do
    stub(Catalog, :shapes, fn
      :linux -> @catalog
      :macos -> []
    end)

    stub(Catalog, :default_shape, fn
      :linux -> Enum.find(@catalog, & &1.default?)
      :macos -> nil
    end)

    stub(Catalog, :xcode_versions, fn -> [] end)
    stub(Catalog, :default_xcode_version, fn -> nil end)

    user = AccountsFixtures.user_fixture()

    %{account: account} =
      AccountsFixtures.organization_fixture(
        name: "profiles-ui-#{System.unique_integer([:positive])}",
        creator: user,
        preload: [:account]
      )

    conn =
      conn
      |> assign(:selected_account, account)
      |> log_in_user(user)

    %{conn: conn, user: user, account: account}
  end

  describe "list page" do
    test "renders the protected linux default that ships with every account",
         %{conn: conn, account: account} do
      # Every account is auto-bootstrapped with the protected `linux`
      # profile (see `Accounts.create_user`/`create_organization`), so
      # the page always shows at least one row — the empty state is
      # only reachable from a manually-broken DB state.
      {:ok, _lv, html} = live(conn, ~p"/#{account.name}/runners/profiles")

      assert html =~ "tuist-linux"
    end

    test "lists profiles with the tuist-<name> dispatch label", %{conn: conn, account: account} do
      {:ok, _} = Profiles.create(account, %{"name" => "default", "vcpus" => 4, "memory_gb" => 16})
      {:ok, _} = Profiles.create(account, %{"name" => "large", "vcpus" => 8, "memory_gb" => 32})

      {:ok, _lv, html} = live(conn, ~p"/#{account.name}/runners/profiles")

      assert html =~ "default"
      assert html =~ "tuist-default"
      assert html =~ "large"
      assert html =~ "tuist-large"
    end

    test "request + confirm deletes the profile", %{conn: conn, account: account} do
      {:ok, profile} = Profiles.create(account, %{"name" => "default", "vcpus" => 4, "memory_gb" => 16})
      {:ok, _} = Profiles.create(account, %{"name" => "large", "vcpus" => 8, "memory_gb" => 32})

      {:ok, lv, _} = live(conn, ~p"/#{account.name}/runners/profiles")

      # Row action opens the confirm modal; only the confirm commits.
      render_hook(lv, "request_delete_profile", %{"id" => to_string(profile.id)})
      assert Profiles.get_by_name(account, "default")

      render_hook(lv, "confirm_delete_profile", %{})
      refute Profiles.get_by_name(account, "default")
      assert Profiles.get_by_name(account, "large")
    end

    test "cancel keeps the profile", %{conn: conn, account: account} do
      {:ok, profile} = Profiles.create(account, %{"name" => "default", "vcpus" => 4, "memory_gb" => 16})
      {:ok, _} = Profiles.create(account, %{"name" => "large", "vcpus" => 8, "memory_gb" => 32})

      {:ok, lv, _} = live(conn, ~p"/#{account.name}/runners/profiles")

      render_hook(lv, "request_delete_profile", %{"id" => to_string(profile.id)})
      render_hook(lv, "cancel_delete_profile", %{})
      assert Profiles.get_by_name(account, "default")
    end

    test "refuses to delete a protected profile", %{conn: conn, account: account} do
      # `:account` is already auto-bootstrapped with the protected `linux`
      # profile by `Accounts.create_user`. Add a user-created sibling so
      # the "only remaining" count-based guard doesn't mask the protected
      # guard — the row count is fine, the protection itself is what
      # should reject the delete.
      default = Profiles.get_by_name(account, "linux")
      assert default.protected
      {:ok, _other} = Profiles.create(account, %{"name" => "other", "vcpus" => 4, "memory_gb" => 16})

      {:ok, lv, html} = live(conn, ~p"/#{account.name}/runners/profiles")
      # Row action is hidden for protected rows.
      refute html =~ ~s(phx-value-id="#{default.id}" phx-click="request_delete_profile")

      # Crafted request still bounces off the server-side guard with
      # the flash, and the row survives.
      render_hook(lv, "request_delete_profile", %{"id" => to_string(default.id)})
      render_hook(lv, "confirm_delete_profile", %{})
      assert Profiles.get_by_name(account, "linux")
    end
  end

  describe "create modal" do
    test "save_profile creates a new profile and resets the form", %{conn: conn, account: account} do
      {:ok, lv, _} = live(conn, ~p"/#{account.name}/runners/profiles")

      # User picks the large shape (default is preselected at 4/16, swap to 8/32)
      render_hook(lv, "select_shape", %{"data" => "8vcpu-32gb"})
      render_hook(lv, "update_form_name", %{"value" => "default"})
      render_hook(lv, "save_profile", %{})

      assert %{name: "default", vcpus: 8, memory_gb: 32} = Profiles.get_by_name(account, "default")
    end

    test "saves the Ubuntu release picked in the OS select and lists it", %{conn: conn, account: account} do
      {:ok, lv, html} = live(conn, ~p"/#{account.name}/runners/profiles")
      assert html =~ "Ubuntu 24.04"

      render_hook(lv, "update_form_name", %{"value" => "jammy"})
      html = render_hook(lv, "select_os_version", %{"data" => "ubuntu-22.04"})
      assert html =~ ~r/id="_lv_portal_wrap_runner-profile-os-dropdown-label-portal">\s*Ubuntu 22.04\s*</
      html = render_hook(lv, "save_profile", %{})

      assert %{os_version: "ubuntu-22.04"} = Profiles.get_by_name(account, "jammy")
      assert html =~ "Ubuntu 22.04"
    end

    test "surfaces validation errors inline without redirecting", %{conn: conn, account: account} do
      {:ok, lv, _} = live(conn, ~p"/#{account.name}/runners/profiles")

      render_hook(lv, "update_form_name", %{"value" => "tuist"})
      html = render_hook(lv, "save_profile", %{})

      # `tuist` is in the reserved-name list (see Profile.@reserved_names)
      assert html =~ "name:" or html =~ "reserved"
      refute Profiles.get_by_name(account, "tuist")
    end
  end

  describe "edit modal" do
    test "open_edit_modal followed by save_profile updates resources, name stays", %{conn: conn, account: account} do
      {:ok, profile} = Profiles.create(account, %{"name" => "default", "vcpus" => 4, "memory_gb" => 16})

      {:ok, lv, _} = live(conn, ~p"/#{account.name}/runners/profiles")

      render_hook(lv, "open_edit_modal", %{"id" => to_string(profile.id)})
      render_hook(lv, "select_shape", %{"data" => "8vcpu-32gb"})
      render_hook(lv, "save_profile", %{})

      assert %{name: "default", vcpus: 8, memory_gb: 32} = Profiles.get_by_name(account, "default")
    end

    test "runs a Linux profile on an account image and back on Ubuntu", %{conn: conn, account: account} do
      stub(Tuist.Environment, :runner_linux_image_pools?, fn -> true end)
      source = "ghcr.io/acme/ci@sha256:#{String.duplicate("c3", 32)}"
      {:ok, image} = Tuist.Images.register(account, %{name: "acme-ci", source: source})
      image |> Ecto.Changeset.change(state: "converted") |> Tuist.Repo.update!()
      {:ok, _unbuilt} = Tuist.Images.register(account, %{name: "unbuilt", source: source})
      {:ok, profile} = Profiles.create(account, %{"name" => "default", "vcpus" => 4, "memory_gb" => 16})

      {:ok, lv, _} = live(conn, ~p"/#{account.name}/runners/profiles")
      html = render_hook(lv, "open_edit_modal", %{"id" => to_string(profile.id)})
      assert html =~ "runner-profile-image-dropdown"
      assert html =~ "acme-ci"
      refute html =~ "unbuilt"

      render_hook(lv, "select_account_image", %{"data" => image.id})
      render_hook(lv, "save_profile", %{})
      assert %{account_image_id: image_id} = Profiles.get_by_name(account, "default")
      assert image_id == image.id
      assert lv |> element("#runner-profiles-table") |> render() =~ "acme-ci"

      render_hook(lv, "open_edit_modal", %{"id" => to_string(profile.id)})
      render_hook(lv, "select_account_image", %{"data" => "default"})
      render_hook(lv, "save_profile", %{})
      assert %{account_image_id: nil} = Profiles.get_by_name(account, "default")
    end

    test "hides the image picker until runners can run account images", %{conn: conn, account: account} do
      stub(Tuist.Environment, :runner_linux_image_pools?, fn -> false end)
      {:ok, profile} = Profiles.create(account, %{"name" => "default", "vcpus" => 4, "memory_gb" => 16})

      {:ok, lv, _} = live(conn, ~p"/#{account.name}/runners/profiles")
      refute render_hook(lv, "open_edit_modal", %{"id" => to_string(profile.id)}) =~ "runner-profile-image-dropdown"
    end

    test "titles the modal for the mode it was opened in", %{conn: conn, account: account} do
      {:ok, profile} = Profiles.create(account, %{"name" => "ci", "vcpus" => 4, "memory_gb" => 16})
      {:ok, lv, html} = live(conn, ~p"/#{account.name}/runners/profiles")
      assert html =~ ~r/id="_lv_portal_wrap_runner-profile-modal-title-portal">\s*New profile\s*</

      html = render_hook(lv, "open_edit_modal", %{"id" => to_string(profile.id)})
      assert html =~ ~r/id="_lv_portal_wrap_runner-profile-modal-title-portal">\s*Edit profile\s*</

      html = render_hook(lv, "dismiss_modal", %{})
      assert html =~ ~r/id="_lv_portal_wrap_runner-profile-modal-title-portal">\s*New profile\s*</
    end

    test "edits the branches that save cache in a collapsed section", %{conn: conn, account: account} do
      {:ok, profile} = Profiles.create(account, %{"name" => "ci", "vcpus" => 4, "memory_gb" => 16})
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/runners/profiles")

      html = render_hook(lv, "open_edit_modal", %{"id" => to_string(profile.id)})
      assert html =~ ~r/data-part="summary">\s*Any branch\s*</
      assert html =~ ~s(id="runner-profile-cache-limit-branches-false")
      refute html =~ ~s(id="runner-profile-cache-default-branch-true")
      refute html =~ ~s(data-part="additional-branches")

      html = render_hook(lv, "toggle_cache_writer_all_branches", %{})
      assert html =~ ~r/data-part="summary">\s*Default branch\s*</
      assert html =~ ~s(aria-expanded="false")
      assert html =~ ~r/id="runner-profile-cache-saving-panel"[^>]*hidden/
      assert html =~ ~s(id="runner-profile-cache-default-branch-true")
      refute html =~ ~s(class="noora-tag")

      html = render_hook(lv, "toggle_cache_saving_section", %{})
      assert html =~ ~s(aria-expanded="true")
      refute html =~ ~r/id="runner-profile-cache-saving-panel"[^>]*hidden/

      render_hook(lv, "add_cache_writer_branch", %{"branch" => " release/* "})
      html = render_hook(lv, "add_cache_writer_branch", %{"branch" => "feature"})
      assert html =~ ~r/class="noora-tag"[^>]*>\s*<span data-part="label">release\/\*</
      assert html =~ "Jobs and pull requests from these branches also save their changes. Use * as a wildcard."
      refute html =~ ~s(data-part="summary")
      html = render_hook(lv, "toggle_cache_saving_section", %{})
      assert html =~ ~r/data-part="summary">\s*Default branch, release\/\* \+ 1 more\s*</
      html = render_hook(lv, "toggle_cache_writer_default_branch", %{})
      assert html =~ ~s(id="runner-profile-cache-default-branch-false")
      assert html =~ ~r/data-part="summary">\s*release\/\*, feature\s*</
      render_hook(lv, "save_profile", %{})

      assert %{
               cache_writer_all_branches: false,
               cache_writer_default_branch: false,
               cache_writer_branches: ["release/*", "feature"]
             } = Profiles.get_by_name(account, "ci")

      render_hook(lv, "open_edit_modal", %{"id" => to_string(profile.id)})
      render_hook(lv, "remove_cache_writer_branch", %{"data" => "release/*"})
      html = render_hook(lv, "remove_cache_writer_branch", %{"data" => "feature"})
      assert html =~ ~r/data-part="summary">\s*No branches\s*</
      html = render_hook(lv, "add_cache_writer_branch", %{"branch" => "*"})
      assert html =~ ~r/data-part="summary">\s*Any branch\s*</
      render_hook(lv, "remove_cache_writer_branch", %{"data" => "*"})
      html = render_hook(lv, "toggle_cache_writer_default_branch", %{})
      assert html =~ ~r/data-part="summary">\s*Default branch\s*</
      render_hook(lv, "save_profile", %{})

      assert %{cache_writer_all_branches: false, cache_writer_default_branch: true, cache_writer_branches: nil} =
               Profiles.get_by_name(account, "ci")
    end

    test "rejects invalid cache writer branches before adding them", %{conn: conn, account: account} do
      {:ok, profile} = Profiles.create(account, %{"name" => "ci", "vcpus" => 4, "memory_gb" => 16})
      {:ok, lv, _} = live(conn, ~p"/#{account.name}/runners/profiles")

      render_hook(lv, "open_edit_modal", %{"id" => to_string(profile.id)})
      render_hook(lv, "toggle_cache_writer_all_branches", %{})
      html = render_hook(lv, "add_cache_writer_branch", %{"branch" => "feature branch"})

      assert html =~ ~r/data-variant="destructive">.*Use a branch name, optionally with \* to match any characters\./s
      refute html =~ ~s(class="noora-alert")
      refute html =~ "Jobs and pull requests from these branches also save their changes."
      refute html =~ ~s(<span data-part="label">feature branch<)
      assert html =~ ~s(value="feature branch")
      html = render_hook(lv, "add_cache_writer_branch", %{"branch" => "feature"})
      refute html =~ "Use a branch name, optionally with * to match any characters."
      render_hook(lv, "save_profile", %{})

      assert %{cache_writer_all_branches: false, cache_writer_default_branch: true, cache_writer_branches: ["feature"]} =
               Profiles.get_by_name(account, "ci")
    end
  end

  describe "cached checkouts" do
    setup %{account: account} do
      stub(Catalog, :shapes, fn
        :linux -> @catalog
        :macos -> [%{vcpus: 6, memory_gb: 14, key: "6vcpu-14gb", default?: true, pool_dispatch_label: ""}]
      end)

      stub(Catalog, :xcode_versions, fn -> [%{xcode_version: "26.5", tag: "26-5", default?: true}] end)

      profile =
        Tuist.Repo.insert!(%Profile{
          account_id: account.id,
          name: "mac",
          platform: :macos,
          vcpus: 6,
          memory_gb: 14,
          xcode_version: "26.5"
        })

      %{profile: profile}
    end

    test "a macOS profile turns them off", %{
      conn: conn,
      account: account,
      profile: profile
    } do
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/runners/profiles")

      html = render_hook(lv, "open_edit_modal", %{"id" => to_string(profile.id)})
      assert html =~ "Cached checkouts"

      render_hook(lv, "toggle_cached_checkouts", %{})
      render_hook(lv, "save_profile", %{})
      refute Profiles.get_by_name(account, "mac").cached_checkouts
    end

    test "a Linux profile turns them off", %{conn: conn, account: account} do
      {:ok, profile} = Profiles.create(account, %{"name" => "ci-linux", "vcpus" => 4, "memory_gb" => 16})
      assert profile.cached_checkouts
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/runners/profiles")

      html = render_hook(lv, "open_edit_modal", %{"id" => to_string(profile.id)})
      assert html =~ "Cached checkouts"

      render_hook(lv, "toggle_cached_checkouts", %{})
      render_hook(lv, "save_profile", %{})
      refute Profiles.get_by_name(account, "ci-linux").cached_checkouts
    end

    test "a Linux profile turns the Docker cache off, and macOS profiles do not offer it", %{
      conn: conn,
      account: account,
      profile: mac
    } do
      {:ok, profile} = Profiles.create(account, %{"name" => "docker-linux", "vcpus" => 4, "memory_gb" => 16})
      assert profile.docker_cache
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/runners/profiles")

      refute render_hook(lv, "open_edit_modal", %{"id" => to_string(mac.id)}) =~ "runner-profile-docker-cache-"
      assert render_hook(lv, "open_edit_modal", %{"id" => to_string(profile.id)}) =~ "runner-profile-docker-cache-true"

      render_hook(lv, "toggle_docker_cache", %{})
      render_hook(lv, "save_profile", %{})
      refute Profiles.get_by_name(account, "docker-linux").docker_cache
      assert Profiles.get_by_name(account, "docker-linux").cached_checkouts
    end

    test "a new Linux profile is created with them on", %{conn: conn, account: account} do
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/runners/profiles")

      assert render_hook(lv, "open_create_modal", %{}) =~ "Cached checkouts"
    end
  end
end
