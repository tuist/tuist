defmodule Tuist.Runners.ProfilesTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import Ecto.Query

  alias Tuist.Environment
  alias Tuist.Runners.Catalog
  alias Tuist.Runners.Profile
  alias Tuist.Runners.Profiles
  alias TuistTestSupport.Fixtures.AccountsFixtures

  @catalog [
    %{vcpus: 1, memory_gb: 2, key: "1vcpu-2gb", default?: false, pool_dispatch_label: ""},
    %{vcpus: 4, memory_gb: 16, key: "4vcpu-16gb", default?: true, pool_dispatch_label: ""},
    %{vcpus: 8, memory_gb: 32, key: "8vcpu-32gb", default?: false, pool_dispatch_label: ""}
  ]

  setup do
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

    %{account: account} =
      AccountsFixtures.organization_fixture(
        name: "profiles-org-#{System.unique_integer([:positive])}",
        preload: [:account]
      )

    # `Accounts.create_organization` auto-bootstraps a protected
    # `linux` profile via `Profiles.create_default_for_account`.
    # The CRUD / matcher tests below assert behaviour on hand-
    # crafted shapes, so start from a clean slate; the default-
    # creation path has its own describe block that exercises the
    # auto-bootstrap directly.
    Tuist.Repo.delete_all(from(p in Profile, where: p.account_id == ^account.id))

    %{account: account}
  end

  describe "account images" do
    setup %{account: account} do
      digest = String.duplicate("c3", 32)
      {:ok, image} = Tuist.Images.register(account, %{name: "custom", source: "ghcr.io/acme/ci@sha256:#{digest}"})
      %{image: image}
    end

    defp convert!(image), do: image |> Ecto.Changeset.change(state: "converted") |> Tuist.Repo.update!()

    defp image_profile(account, image),
      do: Profiles.create(account, %{"name" => "custom", "vcpus" => 4, "memory_gb" => 16, "account_image_id" => image.id})

    test "a profile runs one of the account's converted images on the shape's image pool", %{
      account: account,
      image: image
    } do
      stub(Environment, :runner_linux_image_pools?, fn -> true end)
      image = convert!(image)

      assert {:ok, %Profile{account_image_id: id} = profile} = image_profile(account, image)
      assert id == image.id
      assert Catalog.pool_name(profile) == "#{Environment.runners_linux_pool_name_prefix()}-4vcpu-16gb-images"
    end

    test "refuses an image that has not converted or belongs to another account", %{account: account, image: image} do
      stub(Environment, :runner_linux_image_pools?, fn -> true end)
      other = AccountsFixtures.user_fixture().account
      {:ok, other_image} = Tuist.Images.register(other, %{name: "custom", source: image.source})
      convert!(other_image)

      assert {:error, changeset} = image_profile(account, image)
      assert {"must be one of this account's converted images", _} = changeset.errors[:account_image_id]
      assert {:error, changeset} = image_profile(account, other_image)
      assert {"must be one of this account's converted images", _} = changeset.errors[:account_image_id]
    end

    test "refuses account images where no image pool runs them", %{account: account, image: image} do
      stub(Environment, :runner_linux_image_pools?, fn -> false end)

      assert {:error, changeset} = image_profile(account, convert!(image))
      assert {"account images are not available on runners yet", _} = changeset.errors[:account_image_id]
    end
  end

  describe "create/2" do
    test "persists a valid profile and normalises the name", %{account: account} do
      assert {:ok, %Profile{name: "default", vcpus: 4, memory_gb: 16}} =
               Profiles.create(account, %{"name" => "  Default ", "vcpus" => 4, "memory_gb" => 16})
    end

    test "rejects a shape not in the catalog", %{account: account} do
      assert {:error, %Ecto.Changeset{errors: errors}} =
               Profiles.create(account, %{"name" => "weird", "vcpus" => 7, "memory_gb" => 13})

      assert {"must match one of the available resource configurations", _} = errors[:vcpus]
    end

    test "rejects a reserved name", %{account: account} do
      assert {:error, %Ecto.Changeset{errors: errors}} =
               Profiles.create(account, %{"name" => "tuist", "vcpus" => 4, "memory_gb" => 16})

      assert errors[:name]
    end

    test "rejects a duplicate name for the same account", %{account: account} do
      {:ok, _} = Profiles.create(account, %{"name" => "default", "vcpus" => 4, "memory_gb" => 16})

      assert {:error, %Ecto.Changeset{errors: errors}} =
               Profiles.create(account, %{"name" => "default", "vcpus" => 1, "memory_gb" => 2})

      assert errors[:account_id] || errors[:name]
    end

    test "two accounts can both have a default profile", %{account: account_a} do
      %{account: account_b} =
        AccountsFixtures.organization_fixture(
          name: "profiles-org-b-#{System.unique_integer([:positive])}",
          preload: [:account]
        )

      assert {:ok, _} = Profiles.create(account_a, %{"name" => "default", "vcpus" => 4, "memory_gb" => 16})
      assert {:ok, _} = Profiles.create(account_b, %{"name" => "default", "vcpus" => 1, "memory_gb" => 2})
    end

    test "enforces the per-account cap", %{account: account} do
      for i <- 1..Profiles.max_per_account() do
        {:ok, _} = Profiles.create(account, %{"name" => "p#{i}", "vcpus" => 4, "memory_gb" => 16})
      end

      assert {:error, :max_profiles_reached} =
               Profiles.create(account, %{"name" => "extra", "vcpus" => 4, "memory_gb" => 16})
    end
  end

  describe "macOS OS version" do
    setup do
      macos_shape = %{vcpus: 8, memory_gb: 24, key: "8vcpu-24gb", default?: true}

      stub(Catalog, :shapes, fn
        :linux -> @catalog
        :macos -> [macos_shape]
      end)

      stub(Catalog, :xcode_versions, fn ->
        [%{xcode_version: "27.2", tag: "27-2", default?: true}, %{xcode_version: "26.6", tag: "26-6", default?: false}]
      end)

      tahoe = %{os_version: "macos-26", label: "macOS 26 Tahoe", release: 26, xcode_versions: nil, default?: true}
      golden_gate = %{os_version: "macos-27", label: "macOS 27 Golden Gate", release: 27, xcode_versions: ["27.2"]}
      stub(Catalog, :macos_os_versions, fn -> [Map.put(golden_gate, :default?, false), tahoe] end)
      stub(Catalog, :default_macos_os_version, fn -> tahoe end)
      :ok
    end

    test "a macOS profile takes only the Xcodes built for its macOS", %{account: account} do
      attrs = %{"platform" => "macos", "vcpus" => 8, "memory_gb" => 24, "os_version" => "macos-27"}

      assert {:ok, %Profile{os_version: "macos-27", xcode_version: "27.2"}} =
               Profiles.create(account, Map.merge(attrs, %{"name" => "gate", "xcode_version" => "27.2"}))

      assert {:error, %Ecto.Changeset{errors: errors}} =
               Profiles.create(account, Map.merge(attrs, %{"name" => "gate-old", "xcode_version" => "26.6"}))

      assert {"is not available on this operating system", _} = errors[:xcode_version]

      assert {:error, %Ecto.Changeset{errors: errors}} =
               Profiles.create(account, Map.merge(attrs, %{"name" => "gate-next", "os_version" => "macos-28"}))

      assert errors[:os_version]
    end

    test "a macOS profile without an OS keeps the Tahoe pool through an Xcode change", %{account: account} do
      profile =
        Tuist.Repo.insert!(%Profile{
          account_id: account.id,
          name: "legacy",
          platform: :macos,
          vcpus: 8,
          memory_gb: 24,
          xcode_version: "26.6"
        })

      assert {:ok, %Profile{os_version: nil} = updated} = Profiles.update(profile, %{"xcode_version" => "27.2"})
      assert Catalog.pool_name(updated) == "#{Environment.runners_macos_pool_name_prefix()}-27-2"
    end
  end

  describe "Linux OS version" do
    test "a new Linux profile gets the default OS", %{account: account} do
      assert {:ok, %Profile{os_version: "ubuntu-24.04"}} =
               Profiles.create(account, %{"name" => "default", "vcpus" => 4, "memory_gb" => 16})
    end

    test "a Linux profile can pick another OS, and an unknown one is rejected", %{account: account} do
      assert {:ok, %Profile{os_version: "ubuntu-22.04"}} =
               Profiles.create(account, %{
                 "name" => "jammy",
                 "vcpus" => 4,
                 "memory_gb" => 16,
                 "os_version" => "ubuntu-22.04"
               })

      assert {:error, %Ecto.Changeset{} = changeset} =
               Profiles.create(account, %{
                 "name" => "trusty",
                 "vcpus" => 4,
                 "memory_gb" => 16,
                 "os_version" => "ubuntu-14.04"
               })

      assert Profiles.error_message(changeset) =~ "os_version must be one of: ubuntu-24.04, ubuntu-22.04."
    end

    test "update/2 moves a profile between OS versions and keeps it on other edits", %{account: account} do
      {:ok, profile} = Profiles.create(account, %{"name" => "default", "vcpus" => 4, "memory_gb" => 16})

      assert {:ok, %Profile{os_version: "ubuntu-22.04"} = profile} =
               Profiles.update(profile, %{"os_version" => "ubuntu-22.04"})

      assert {:ok, %Profile{os_version: "ubuntu-22.04", vcpus: 8}} =
               Profiles.update(profile, %{"vcpus" => 8, "memory_gb" => 32})
    end

    test "a Linux row without an OS picks up the default on a resource edit", %{account: account} do
      {:ok, profile} = Profiles.create(account, %{"name" => "legacy", "vcpus" => 4, "memory_gb" => 16})
      {1, _} = Tuist.Repo.update_all(from(p in Profile, where: p.id == ^profile.id), set: [os_version: nil])

      assert {:ok, %Profile{os_version: "ubuntu-24.04", vcpus: 8}} =
               Profiles.update(Tuist.Repo.reload!(profile), %{"vcpus" => 8, "memory_gb" => 32})
    end
  end

  describe "update/2" do
    test "ignores attempts to change the name", %{account: account} do
      {:ok, profile} = Profiles.create(account, %{"name" => "default", "vcpus" => 4, "memory_gb" => 16})

      assert {:ok, updated} =
               Profiles.update(profile, %{"name" => "renamed", "vcpus" => 1, "memory_gb" => 2})

      assert updated.name == "default"
      assert updated.vcpus == 1
      assert updated.memory_gb == 2
    end

    test "stores the default branch toggle and an ordered, deduplicated list of additional branches", %{
      account: account
    } do
      {:ok, profile} = Profiles.create(account, %{"name" => "default", "vcpus" => 4, "memory_gb" => 16})
      assert profile.cache_writer_default_branch
      assert profile.cache_writer_all_branches
      assert is_nil(profile.cache_writer_branches)

      assert {:ok, updated} =
               Profiles.update(profile, %{"cache_writer_branches" => ["release/*", " main ", "main", "*"]})

      assert updated.cache_writer_branches == ["release/*", "main", "*"]
      assert {:ok, %{cache_writer_branches: nil}} = Profiles.update(updated, %{"cache_writer_branches" => nil})
      assert {:ok, %{cache_writer_branches: nil}} = Profiles.update(updated, %{"cache_writer_branches" => []})

      assert {:ok, %{cache_writer_default_branch: false, cache_writer_branches: ["release/*", "main", "*"]}} =
               Profiles.update(updated, %{cache_writer_default_branch: false})

      assert {:error, %Ecto.Changeset{errors: errors}} =
               Profiles.update(updated, %{cache_writer_default_branch: nil})

      assert errors[:cache_writer_default_branch]

      assert {:ok, %{cache_writer_all_branches: false, cache_writer_branches: ["release/*", "main", "*"]}} =
               Profiles.update(updated, %{cache_writer_all_branches: false})

      assert {:error, %Ecto.Changeset{errors: errors}} = Profiles.update(updated, %{cache_writer_all_branches: nil})
      assert errors[:cache_writer_all_branches]
    end

    test "rejects invalid refs and more than the branch limit", %{account: account} do
      {:ok, profile} = Profiles.create(account, %{"name" => "default", "vcpus" => 4, "memory_gb" => 16})

      for value <- [
            "main",
            ["a b"],
            ["a?b"],
            ["a\nb"],
            ["a..b"],
            ["x.lock"],
            [String.duplicate("a", 201)],
            Enum.map(1..21, &"branch-#{&1}")
          ] do
        assert {:error, %Ecto.Changeset{errors: errors}} =
                 Profiles.update(profile, %{"cache_writer_branches" => value})

        assert errors[:cache_writer_branches]
      end
    end
  end

  describe "update/2 against a changed catalog" do
    test "validates the shape only when the update changes it", %{account: account} do
      profile =
        Tuist.Repo.insert!(%Profile{account_id: account.id, name: "retired", platform: :linux, vcpus: 7, memory_gb: 13})

      assert {:ok, %Profile{cache_writer_branches: ["develop"], vcpus: 7}} =
               Profiles.update(profile, %{"cache_writer_branches" => ["develop"]})

      assert {:error, %Ecto.Changeset{errors: errors}} =
               Profiles.update(profile, %{"vcpus" => 7, "cache_writer_branches" => ["main"]})

      assert errors[:vcpus]

      assert {:ok, %Profile{vcpus: 8, memory_gb: 32}} = Profiles.update(profile, %{"vcpus" => 8, "memory_gb" => 32})
    end
  end

  describe "error_message/1" do
    test "lists the catalog's shapes for an unavailable shape", %{account: account} do
      {:error, changeset} = Profiles.create(account, %{"name" => "weird", "vcpus" => 7, "memory_gb" => 13})

      assert Profiles.error_message(changeset) ==
               "vcpus and memory_gb must match an available linux shape: 1 vCPU / 2 GB, 4 vCPU / 16 GB, 8 vCPU / 32 GB."
    end

    test "describes other validation errors by field", %{account: account} do
      {:error, changeset} = Profiles.create(account, %{"name" => "tuist", "vcpus" => 4})

      message = Profiles.error_message(changeset)
      assert message =~ "memory_gb can't be blank."
      assert message =~ "name is reserved."
    end

    test "describes the profile limit and protected profiles" do
      assert Profiles.error_message(:max_profiles_reached) =~ "maximum of 10 runner profiles"
      assert Profiles.error_message(:protected) == "This profile is a default and can't be deleted."
    end
  end

  describe "Profile.cache_writer_branch?/2" do
    test "matches exact names and * across path segments" do
      assert Profile.cache_writer_branch?(["main"], "main")
      refute Profile.cache_writer_branch?(["main"], "main-2")
      assert Profile.cache_writer_branch?(["release/*"], "release/1.0")
      assert Profile.cache_writer_branch?(["release/*"], "release/a/b")
      refute Profile.cache_writer_branch?(["release/*"], "releases/1.0")
      assert Profile.cache_writer_branch?(["feature*"], "feature/x")
      assert Profile.cache_writer_branch?(["*"], "anything/at/all")
      refute Profile.cache_writer_branch?(["v1.0"], "v1x0")
      refute Profile.cache_writer_branch?([], "main")
      refute Profile.cache_writer_branch?(["*"], nil)
    end

    test "matches a merge queue's branch only by a pattern that names the queue" do
      branch = "gh-readonly-queue/main/pr-7-abc"
      assert Profile.cache_writer_branch?(["gh-readonly-queue/*"], branch)
      assert Profile.cache_writer_branch?(["gh-readonly-queue*"], branch)
      assert Profile.cache_writer_branch?(["*", "gh-readonly-queue/main/*"], branch)
      refute Profile.cache_writer_branch?(["*", "gh-*", "gh-readonly-queue/release/*"], branch)
    end
  end

  describe "cached checkouts" do
    test "are on by default and turned off without validating the shape again", %{account: account} do
      {:ok, profile} = Profiles.create(account, %{"name" => "ci", "vcpus" => 4, "memory_gb" => 16})
      assert profile.cached_checkouts

      stub(Catalog, :shapes, fn _ -> [] end)
      assert {:ok, %{cached_checkouts: false}} = Profiles.update(profile, %{"cached_checkouts" => false})
      assert Profiles.get_for_dispatch_label(account.id, Profile.dispatch_label(profile)).id == profile.id
      assert is_nil(Profiles.get_for_dispatch_label(account.id, "shape-linux-4vcpu-16gb"))
    end
  end

  describe "lock_for_dispatch_label/2" do
    test "resolves profile labels and ignores legacy pool and other account labels", %{account: account} do
      {:ok, profile} = Profiles.create(account, %{"name" => "ci", "vcpus" => 4, "memory_gb" => 16})
      other = AccountsFixtures.account_fixture()

      Tuist.Repo.transaction(fn ->
        assert Profiles.lock_for_dispatch_label(account.id, Profile.dispatch_label(profile)).id == profile.id
        assert is_nil(Profiles.lock_for_dispatch_label(other.id, Profile.dispatch_label(profile)))
        assert is_nil(Profiles.lock_for_dispatch_label(account.id, "shape-linux-4vcpu-16gb"))
        assert is_nil(Profiles.lock_for_dispatch_label(account.id, ""))
        assert is_nil(Profiles.lock_for_dispatch_label(account.id, nil))
      end)
    end
  end

  describe "match_for_dispatch/2" do
    test "returns the profile whose tuist-<name> label is requested", %{account: account} do
      {:ok, profile} = Profiles.create(account, %{"name" => "large", "vcpus" => 8, "memory_gb" => 32})

      assert {:ok, ^profile} =
               Profiles.match_for_dispatch(account, ["self-hosted", "tuist-large"])
    end

    test "is case-insensitive on label comparison", %{account: account} do
      {:ok, profile} = Profiles.create(account, %{"name" => "default", "vcpus" => 4, "memory_gb" => 16})

      assert {:ok, ^profile} =
               Profiles.match_for_dispatch(account, ["Self-Hosted", "TUIST-default"])
    end

    test "returns :no_matching_profile when nothing matches", %{account: account} do
      {:ok, _} = Profiles.create(account, %{"name" => "default", "vcpus" => 4, "memory_gb" => 16})

      assert {:error, :no_matching_profile} =
               Profiles.match_for_dispatch(account, ["self-hosted", "tuist-large"])
    end

    test "returns :no_matching_profile when the account has no profiles", %{account: account} do
      assert {:error, :no_matching_profile} =
               Profiles.match_for_dispatch(account, ["self-hosted", "tuist-default"])
    end

    test "on staging, matches under the tuist-staging- prefix and ignores plain tuist-",
         %{account: account} do
      # The shared GitHub App fans `workflow_job` events out to every
      # env's server, so each env's profiles must occupy a disjoint
      # label namespace — otherwise a production `tuist-foo` job
      # would also match staging's `foo` profile and double-dispatch.
      stub(Environment, :env, fn -> :stag end)
      {:ok, profile} = Profiles.create(account, %{"name" => "foo", "vcpus" => 4, "memory_gb" => 16})

      assert {:ok, ^profile} =
               Profiles.match_for_dispatch(account, ["self-hosted", "tuist-staging-foo"])

      assert {:error, :no_matching_profile} =
               Profiles.match_for_dispatch(account, ["self-hosted", "tuist-foo"])
    end

    test "on canary, matches under the tuist-canary- prefix", %{account: account} do
      stub(Environment, :env, fn -> :can end)
      {:ok, profile} = Profiles.create(account, %{"name" => "foo", "vcpus" => 4, "memory_gb" => 16})

      assert {:ok, ^profile} =
               Profiles.match_for_dispatch(account, ["self-hosted", "tuist-canary-foo"])
    end
  end

  describe "create_default_for_account/1" do
    test "inserts the protected `linux` profile at the catalog default shape",
         %{account: account} do
      assert {:ok, profile} = Profiles.create_default_for_account(account)
      assert profile.name == "linux"
      assert profile.protected
      assert profile.vcpus == 4
      assert profile.memory_gb == 16
      assert profile.cache_writer_all_branches
    end

    test "is idempotent — second call is a no-op on `(account_id, name)` conflict",
         %{account: account} do
      {:ok, first} = Profiles.create_default_for_account(account)
      assert {:ok, _} = Profiles.create_default_for_account(account)

      assert [%Profile{id: id}] = Profiles.list_for_account(account)
      assert id == first.id
    end

    test "bypasses the per-account cap", %{account: account} do
      # Fill the cap with user-created profiles.
      for i <- 1..Profiles.max_per_account() do
        {:ok, _} = Profiles.create(account, %{"name" => "u#{i}", "vcpus" => 4, "memory_gb" => 16})
      end

      # The default still slots in.
      assert {:ok, profile} = Profiles.create_default_for_account(account)
      assert profile.protected
    end
  end

  describe "delete/1 — protected guard" do
    test "refuses to delete a protected profile", %{account: account} do
      {:ok, default} = Profiles.create_default_for_account(account)

      assert {:error, :protected} = Profiles.delete(default)
      assert Profiles.get_by_name(account, default.name)
    end
  end

  describe "Profile.prefix/0" do
    test "is plain tuist- on production" do
      stub(Environment, :env, fn -> :prod end)
      assert "tuist-" == Profile.prefix()
    end

    test "is tuist-staging- on staging" do
      stub(Environment, :env, fn -> :stag end)
      assert "tuist-staging-" == Profile.prefix()
    end

    test "is tuist-canary- on canary" do
      stub(Environment, :env, fn -> :can end)
      assert "tuist-canary-" == Profile.prefix()
    end
  end

  describe "delete/1" do
    test "removes the profile", %{account: account} do
      {:ok, profile} = Profiles.create(account, %{"name" => "default", "vcpus" => 4, "memory_gb" => 16})

      assert {:ok, _} = Profiles.delete(profile)
      assert Profiles.list_for_account(account) == []
    end
  end
end
