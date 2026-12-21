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

  test "is hidden from members who cannot update the account", %{conn: conn, account: account} do
    member = AccountsFixtures.user_fixture()
    {:ok, organization} = Tuist.Accounts.get_organization_by_id(account.organization_id)
    Tuist.Accounts.add_user_to_organization(member, organization)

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
    assert rows =~ "1 reference"
    assert rows =~ "Not built"
    assert rows =~ "Unused"
    assert rows =~ "docker.io/library/ubuntu@abababababab"
  end

  test "explains a failed build and lists what uses the image", %{conn: conn, account: account} do
    {:ok, image} = Images.register(account, %{name: "broken", source: @source})

    image =
      image
      |> Ecto.Changeset.change(state: "failed", build_error: "conversion_failed", build_message: "no /bin/sh in <url>")
      |> Repo.update!()

    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/images/#{image.id}")
    assert lv |> element("#image-build-failure") |> render() =~ "no /bin/sh in &lt;url&gt;"
    refute has_element?(lv, "#image-sandbox-template")

    image |> Ecto.Changeset.change(build_message: nil, build_error: "build_job_lost") |> Repo.update!()
    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/images/#{image.id}")
    assert lv |> element("#image-build-failure") |> render() =~ "stopped unexpectedly"
  end

  test "shows the sandbox template and refuses to delete an image in use", %{conn: conn, account: account} do
    {:ok, image} = Images.register(account, %{name: "ready", source: @source})
    converted!(image)
    profile!(account, image, "linux-images")

    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/images/#{image.id}")
    assert lv |> element("#image-sandbox-template") |> render() =~ "img-#{String.duplicate("cd", 32)}"
    assert lv |> element("#image-references-table") |> render() =~ "linux-images"

    assert render_click(lv, "delete", %{}) =~ "Remove the image from the profiles"
    assert {:ok, _} = Images.get(account, image.id)

    Repo.delete_all(from p in Profile, where: p.account_image_id == ^image.id)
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
    assert lv |> element("#image-versions-table") |> render() =~ "docker.io/library/ubuntu@abababababab"
    assert render_hook(lv, "update_source", %{"source" => @source}) =~ "image-update-error"

    render_hook(lv, "update_source_form", %{"source" => " #{new_source} "})
    render_hook(lv, "update_source", %{})

    assert lv |> element("#image-pending-update") |> render() =~ "ghcr.io/example/image@121212121212"
    assert lv |> element("#image-source") |> render() =~ @source
    refute has_element?(lv, "#update-image")
    refute has_element?(lv, "#delete-image")
    assert {:error, :build_in_progress} = Images.delete(account, image.id)

    Repo.update_all(from(i in Image, where: i.replaces_id == ^image.id),
      set: [state: "failed", build_error: "build_deadline_exceeded"]
    )

    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/images/#{image.id}")
    assert lv |> element("#image-update-failure") |> render() =~ "did not finish before its deadline"
    assert has_element?(lv, "#update-image")
    assert has_element?(lv, "#delete-image")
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
