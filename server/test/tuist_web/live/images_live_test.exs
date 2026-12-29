defmodule TuistWeb.ImagesLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use TuistTestSupport.Cases.LiveCase
  use Mimic

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Tuist.Images
  alias Tuist.Images.Image
  alias Tuist.Repo
  alias Tuist.Runners.Profile
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistWeb.Errors.NotFoundError

  @source "docker.io/library/ubuntu@sha256:#{String.duplicate("ab", 32)}"

  setup %{conn: conn} do
    user = AccountsFixtures.user_fixture()

    %{account: account} =
      AccountsFixtures.organization_fixture(name: "images-org", creator: user, preload: [:account])

    %{conn: log_in_user(conn, user), user: user, account: account}
  end

  test "is hidden without the account_images flag on canary and production", %{conn: conn, account: account} do
    stub(Tuist.Environment, :env, fn -> :prod end)
    assert_raise NotFoundError, fn -> live(conn, ~p"/#{account.name}/images") end

    FunWithFlags.enable(:account_images, for_actor: account)
    assert {:ok, _lv, _html} = live(conn, ~p"/#{account.name}/images")
  end

  test "is hidden from members, even those allowed to manage organization settings", %{conn: conn, account: account} do
    member = AccountsFixtures.user_fixture()
    {:ok, organization} = Tuist.Accounts.get_organization_by_id(account.organization_id)
    Tuist.Accounts.add_user_to_organization(member, organization)
    AccountsFixtures.grant_role_permissions(organization, :user, ["account:organization:write"])

    assert_raise NotFoundError, fn ->
      conn |> log_in_user(member) |> live(~p"/#{account.name}/images")
    end
  end

  test "registers an image and shows a validation error for a malformed source", %{conn: conn, account: account} do
    {:ok, lv, html} = live(conn, ~p"/#{account.name}/images")
    assert html =~ "No images yet"

    # The modal renders through a portal, so drive its form with hooks.
    assert render_hook(lv, "register", %{"name" => "ubuntu", "source" => "Ubuntu:Latest"}) =~ "image-form-error"
    assert Images.list(account) == []

    # A change event alone keeps the values a later submit without fields uses.
    render_hook(lv, "update_form", %{"source" => " #{@source} "})
    render_hook(lv, "register", %{})

    assert [%Image{name: "ubuntu", source: @source, id: id}] = Images.list(account)
    assert_redirect(lv, ~p"/#{account.name}/images/#{id}")
  end

  test "lists images with their state and usage", %{conn: conn, account: account} do
    {:ok, ready} = Images.register(account, %{name: "ready", source: @source})
    {:ok, _} = Images.register(account, %{name: "plain", source: @source})
    converted!(ready)
    profile!(account, ready, "linux-images")

    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/images")
    rows = lv |> element("#images-table") |> render()

    assert rows =~ "ready"
    assert rows =~ "Ready"
    assert rows =~ "Not built"
    # Like Blacksmith's list, rows name the image; its source is on its page.
    refute rows =~ "docker.io/library/ubuntu"
  end

  test "searches, filters and sorts the images table", %{conn: conn, account: account} do
    {:ok, ready} = Images.register(account, %{name: "beta", source: @source})
    {:ok, _} = Images.register(account, %{name: "alpha", source: @source})
    {:ok, _} = Images.register(account, %{name: "gamma", source: @source})
    converted!(ready)

    names = fn lv ->
      rows = lv |> element("#images-table") |> render()
      ~w(alpha beta gamma) |> Enum.filter(&(rows =~ &1)) |> Enum.sort_by(&:binary.match(rows, &1))
    end

    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/images?sort_by=name&sort_order=asc")
    assert names.(lv) == ["alpha", "beta", "gamma"]

    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/images?sort_by=name&sort_order=desc")
    assert names.(lv) == ["gamma", "beta", "alpha"]

    {:ok, lv, _html} =
      live(conn, ~p"/#{account.name}/images?filter_status_op===&filter_status_val=not_built&sort_by=name")

    assert names.(lv) == ["alpha", "gamma"]

    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/images")
    render_change(lv, "search", %{"search" => "GAM"})
    assert_patch(lv, ~p"/#{account.name}/images?search=GAM")
    assert names.(lv) == ["gamma"]

    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/images?search=nothing")
    assert render(lv) =~ "No matching images"
  end

  test "lists an image's builds and opens each on its own page", %{conn: conn, account: account} do
    {:ok, image} = Images.register(account, %{name: "tools", dockerfile: "FROM ubuntu:24.04\nRUN npm i -g pnpm\n"})

    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/images/#{image.id}")
    # An image that never started a build has no Builds tab.
    refute render(lv) =~ "tab=builds"

    insert_build = fn minutes_ago, attrs ->
      Repo.insert!(
        struct(
          %Tuist.Images.Build{
            build_id: Ecto.UUID.generate(),
            image_id: image.id,
            account_id: account.id,
            kind: "build",
            dockerfile: image.dockerfile,
            state: "failed",
            build_error: "image_build_failed",
            requested_at: DateTime.add(DateTime.utc_now(:second), -minutes_ago, :minute),
            finished_at: DateTime.add(DateTime.utc_now(:second), -minutes_ago + 2, :minute)
          },
          attrs
        )
      )
    end

    older = insert_build.(60, log: "#3 E: Unable to locate package curl\n", build_message: "no /bin/sh in <url>")

    latest =
      insert_build.(10, log: "#6 0.211 /bin/sh: 1: npm: not found\n", build_error: "build_deadline_exceeded")

    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/images/#{image.id}?tab=builds")
    table = lv |> element("#image-builds-table") |> render()
    assert table =~ "2m 0"
    assert table =~ latest.build_id |> String.split("-") |> hd()
    # The tab is only the list; each build's output is on its own page.
    refute has_element?(lv, "#image-build-log")

    ids = fn lv ->
      lv |> render() |> Floki.parse_document!() |> Floki.find("#image-builds-table tbody tr[id]") |> Floki.attribute("id")
    end

    # Newest first by default; the start time and duration sort both ways.
    assert ids.(lv) == ["image-build-#{latest.build_id}", "image-build-#{older.build_id}"]

    {:ok, lv, _html} =
      live(conn, ~p"/#{account.name}/images/#{image.id}?tab=builds&build_sort_by=started_at&build_sort_order=asc")

    assert ids.(lv) == ["image-build-#{older.build_id}", "image-build-#{latest.build_id}"]

    {:ok, lv, _html} =
      live(conn, ~p"/#{account.name}/images/#{image.id}?tab=builds&filter_type_op===&filter_type_val=update")

    assert ids.(lv) == []
    assert render(lv) =~ "No matching builds"

    {:ok, lv, _html} =
      live(conn, ~p"/#{account.name}/images/#{image.id}?tab=builds&filter_status_op===&filter_status_val=failed")

    assert length(ids.(lv)) == 2

    {:ok, lv, _html} =
      lv
      |> element(~s(#image-build-#{older.build_id} a[data-part="row-link"]))
      |> render_click()
      |> follow_redirect(conn, ~p"/#{account.name}/images/#{image.id}/builds/#{older.build_id}")

    assert lv |> element("#image-build-state") |> render() =~ "Failed"
    assert lv |> element("#image-build-error") |> render() =~ "no /bin/sh in &lt;url&gt;"
    assert lv |> element("#image-build-dockerfile") |> render() =~ "npm i -g pnpm"
    # The log has its own tab.
    refute has_element?(lv, "#image-build-log")

    lv |> element("a.noora-tab-menu-horizontal-item", "Log") |> render_click()
    assert_patch(lv, ~p"/#{account.name}/images/#{image.id}/builds/#{older.build_id}?tab=log")
    assert lv |> element("#image-build-log") |> render() =~ "Unable to locate package curl"
    refute has_element?(lv, "#image-build-dockerfile")

    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/images/#{image.id}/builds/#{latest.build_id}")
    assert lv |> element("#image-build-error") |> render() =~ "did not finish before its deadline"

    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/images/#{image.id}/builds/#{latest.build_id}?tab=log")
    assert lv |> element("#image-build-log") |> render() =~ "npm: not found"

    assert_raise NotFoundError, fn ->
      live(conn, ~p"/#{account.name}/images/#{image.id}/builds/#{Ecto.UUID.generate()}")
    end
  end

  test "shows the sandbox template and refuses to delete an image in use", %{conn: conn, account: account} do
    {:ok, image} = Images.register(account, %{name: "ready", source: @source})
    converted!(image)
    profile!(account, image, "linux-images")

    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/images/#{image.id}")
    assert lv |> element("#image-sandbox-template") |> render() =~ "img-#{String.duplicate("cd", 32)}"
    assert lv |> element("#image-used-by") |> render() =~ "1 runner profile"
    # The delete modal's body is portaled, so it is read from the rendered page.
    page = lv |> render() |> Floki.parse_document!()
    assert page |> Floki.find("#image-references li") |> Floki.text() =~ "linux-images"
    assert Floki.find(page, "#confirm-delete-image") == []

    assert render_click(lv, "delete", %{}) =~ "Remove the image from the profiles"
    assert {:ok, _} = Images.get(account, image.id)

    Repo.delete_all(from p in Profile, where: p.account_image_id == ^image.id)
    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/images/#{image.id}")
    assert lv |> element("#image-used-by") |> render() =~ "Not used"
    assert lv |> render() |> Floki.parse_document!() |> Floki.find("#confirm-delete-image") != []
    render_click(lv, "delete", %{})
    assert_redirect(lv, ~p"/#{account.name}/images")
    assert {:error, :not_found} = Images.get(account, image.id)
  end

  test "updates a built image's source and shows the update until it lands", %{conn: conn, account: account} do
    stub(Tuist.Environment, :account_image_builder, fn ->
      "ghcr.io/tuist/tuist-sandbox-template@sha256:#{String.duplicate("b", 64)}"
    end)

    {:ok, image} = Images.register(account, %{name: "ready", source: @source})
    converted!(image)
    new_source = "ghcr.io/example/image@sha256:#{String.duplicate("12", 32)}"

    Repo.insert!(%Tuist.Images.Version{
      image_id: image.id,
      account_id: account.id,
      source: @source,
      sandbox_template: "img-#{String.duplicate("cd", 32)}",
      build_id: Ecto.UUID.generate(),
      inserted_at: DateTime.utc_now(:second)
    })

    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/images/#{image.id}")
    assert has_element?(lv, "#image-usage-chart")
    refute has_element?(lv, "#image-versions-table")

    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/images/#{image.id}?tab=versions")
    assert lv |> element("#image-versions-table") |> render() =~ "docker.io/library/ubuntu@abababababab"
    assert render_hook(lv, "update_source", %{"source" => @source}) =~ "image-update-error"

    render_hook(lv, "update_source_form", %{"source" => " #{new_source} "})
    render_hook(lv, "update_source", %{})

    # Starting an update opens the Builds tab, whose newest row is the update.
    assert_patch(lv, ~p"/#{account.name}/images/#{image.id}?tab=builds")
    builds = lv |> element("#image-builds-table") |> render()
    assert builds =~ "Update"
    assert builds =~ "Queued"

    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/images/#{image.id}?tab=versions")
    assert lv |> element("#image-versions-table") |> render() =~ "Building"
    assert lv |> element("#image-pending-update") |> render() =~ "ghcr.io/example/image@121212121212"

    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/images/#{image.id}")
    assert lv |> element("#image-source") |> render() =~ @source
    refute has_element?(lv, "#update-image")
    refute has_element?(lv, "#delete-image")
    assert {:error, :build_in_progress} = Images.delete(account, image.id)

    Repo.update_all(from(i in Image, where: i.replaces_id == ^image.id),
      set: [state: "failed", build_error: "build_deadline_exceeded"]
    )

    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/images/#{image.id}")
    assert has_element?(lv, "#update-image")
    assert has_element?(lv, "#delete-image")
  end

  test "registers a Dockerfile image and edits its Dockerfile", %{conn: conn, account: account} do
    stub(Tuist.Environment, :account_image_builder, fn ->
      "ghcr.io/tuist/tuist-sandbox-template@sha256:#{String.duplicate("b", 64)}"
    end)

    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/images")
    render_hook(lv, "select_form_kind", %{"kind" => "dockerfile"})
    render_hook(lv, "register", %{"name" => "tools", "dockerfile" => "FROM ubuntu:24.04\nRUN apt-get update\n"})

    assert [%Image{name: "tools", source: nil, dockerfile: "FROM ubuntu:24.04\nRUN apt-get update\n", id: id}] =
             Images.list(account)

    assert_redirect(lv, ~p"/#{account.name}/images/#{id}")

    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/images/#{id}")
    assert lv |> element("#image-dockerfile") |> render() =~ "RUN apt-get update"

    # Before its first build, the Dockerfile is edited in place and built.
    stub(Tuist.Environment, :account_image_registry_host, fn -> "images.example.com" end)
    stub(Tuist.Environment, :account_image_registry_signing_key, fn -> "key" end)
    stub(Tuist.Environment, :account_image_registry_signing_cert, fn -> "cert" end)

    stub(Tuist.Environment, :account_image_source_builder, fn ->
      "docker.io/moby/buildkit:v0.35.2@sha256:#{String.duplicate("e", 64)}"
    end)

    assert lv |> element("#update-image") |> render() =~ "Edit"
    render_hook(lv, "update_modal_open_change", %{"open" => true})

    edited = "FROM ubuntu:24.04\nRUN apt-get update && apt-get install -y git\n"
    render_hook(lv, "update_source", %{"dockerfile" => edited})

    assert %Image{dockerfile: ^edited, state: "queued"} = Repo.get!(Image, id)
    assert Images.pending_update(Repo.get!(Image, id)) == nil
  end

  test "does not open another account's image", %{conn: conn, account: account} do
    {:ok, foreign} = Images.register(AccountsFixtures.user_fixture().account, %{name: "other", source: @source})

    assert_raise NotFoundError, fn -> live(conn, ~p"/#{account.name}/images/#{foreign.id}") end
  end

  test "reports that builds are disabled without a builder", %{conn: conn, account: account} do
    stub(Tuist.Environment, :account_image_builder, fn -> nil end)
    {:ok, image} = Images.register(account, %{name: "ubuntu", source: @source})

    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/images/#{image.id}")
    assert render_click(lv, "build", %{}) =~ "Image builds are not enabled."
    assert {:ok, %Image{state: "registered"}} = Images.get(account, image.id)
  end

  defp converted!(image) do
    image
    |> Ecto.Changeset.change(state: "converted", artifact: %{"sha256" => String.duplicate("cd", 32)})
    |> Repo.update!()
  end

  defp profile!(account, image, name) do
    Repo.insert!(%Profile{
      account_id: account.id,
      name: name,
      platform: :linux,
      vcpus: 4,
      memory_gb: 16,
      account_image_id: image.id
    })
  end
end
