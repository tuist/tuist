defmodule TuistWeb.API.ImagesControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  alias Tuist.Accounts
  alias Tuist.Images
  alias Tuist.Images.Image
  alias TuistTestSupport.Fixtures.AccountsFixtures

  require Logger

  @attrs %{name: "ubuntu", source: "docker.io/library/ubuntu@sha256:#{String.duplicate("ab", 32)}"}

  setup %{conn: conn} do
    user = AccountsFixtures.user_fixture()

    %{
      user: user,
      account: user.account,
      path: "/api/accounts/#{user.account.name}/images",
      conn: conn |> TuistWeb.Authentication.put_current_user(user) |> put_req_header("content-type", "application/json")
    }
  end

  test "registers, replays, lists, reads and deletes only metadata", %{conn: conn, path: path} do
    created = post(conn, path, @attrs)
    body = json_response(created, 201)
    assert body["source"] == @attrs.source
    assert body["state"] == "registered"
    assert body["target_platform"] == "linux/amd64"
    assert get_resp_header(created, "cache-control") == ["private, no-store"]
    assert json_response(post(conn, path, @attrs), 201) == body
    assert json_response(get(conn, path), 200) == %{"images" => [body]}
    assert json_response(get(conn, "#{path}/#{body["id"]}"), 200) == body

    assert response(delete(conn, "#{path}/#{body["id"]}"), 204) == ""
    assert json_response(get(conn, "#{path}/#{body["id"]}"), 404)["message"] == "Image not found."
    assert json_response(get(conn, "#{path}/invalid"), 404)["message"] == "Image not found."
  end

  test "lists what uses an image and names it when a delete is refused", %{conn: conn, path: path, account: account} do
    {:ok, image} = Images.register(account, @attrs)
    assert json_response(get(conn, "#{path}/#{image.id}"), 200)["used_by"] == []

    profile =
      Tuist.Repo.insert!(%Tuist.Runners.Profile{
        account_id: account.id,
        name: "linux-images",
        platform: :linux,
        vcpus: 4,
        memory_gb: 16,
        account_image_id: image.id
      })

    environment = TuistTestSupport.Fixtures.SandboxesFixtures.agent_environment_fixture(account: account)
    environment |> Ecto.Changeset.change(account_image_id: image.id) |> Tuist.Repo.update!()

    used_by = [
      %{"kind" => "agent_environment", "id" => environment.id, "name" => environment.name},
      %{"kind" => "runner_profile", "id" => profile.id, "name" => "linux-images"}
    ]

    assert json_response(get(conn, "#{path}/#{image.id}"), 200)["used_by"] == used_by
    assert [%{"used_by" => ^used_by}] = json_response(get(conn, path), 200)["images"]

    message = json_response(delete(conn, "#{path}/#{image.id}"), 409)["message"]
    assert message =~ "runner profile linux-images"
    assert message =~ "agent environment #{environment.name}"
  end

  test "requires the account_images flag on canary and production", %{conn: conn, path: path, account: account} do
    stub(Tuist.Environment, :env, fn -> :prod end)

    assert json_response(get(conn, path), 403)["message"] =~ "early access"
    assert json_response(post(conn, path, @attrs), 403)
    assert Images.list(account) == []

    FunWithFlags.enable(:account_images, for_actor: account)
    assert json_response(get(conn, path), 200) == %{"images" => []}
  end

  test "cannot select another account's image through an authorized account", %{conn: conn, path: path} do
    foreign_account = AccountsFixtures.user_fixture().account
    {:ok, image} = Images.register(foreign_account, @attrs)

    assert json_response(get(conn, "#{path}/#{image.id}"), 404)["message"] == "Image not found."
    assert json_response(delete(conn, "#{path}/#{image.id}"), 404)["message"] == "Image not found."
    assert json_response(get(conn, path), 200) == %{"images" => []}
    assert {:ok, ^image} = Images.get(foreign_account, image.id)
  end

  test "rejects malformed sources, name repointing and client-owned status or account fields", %{conn: conn, path: path} do
    assert json_response(post(conn, path, %{@attrs | source: "Ubuntu:Latest"}), 422)["errors"]["source"]
    assert json_response(post(conn, path, @attrs), 201)

    other_source = "ghcr.io/example/image@sha256:#{String.duplicate("12", 32)}"
    assert json_response(post(conn, path, %{@attrs | source: other_source}), 422)["errors"]["name"]

    for fields <- [
          %{state: "ready"},
          %{account_id: 1},
          %{credentials: "not-supported"},
          %{target_platform: "linux/arm64"}
        ] do
      assert json_response(post(conn, path, Map.merge(@attrs, fields)), 400)
    end
  end

  test "updates start a build beside the image and report it as pending", %{conn: conn, path: path, account: account} do
    stub(Tuist.Environment, :account_image_builder, fn ->
      "ghcr.io/tuist/tuist-sandbox-template@sha256:#{String.duplicate("b", 64)}"
    end)

    image = json_response(post(conn, path, @attrs), 201)
    image_path = "#{path}/#{image["id"]}"
    new_source = "ghcr.io/example/image@sha256:#{String.duplicate("12", 32)}"

    # Updates build beside a converted image; one that never converted is edited in place.
    Image
    |> Tuist.Repo.get!(image["id"])
    |> Ecto.Changeset.change(state: "converted", artifact: %{"sha256" => String.duplicate("c", 64)})
    |> Tuist.Repo.update!()

    assert json_response(patch(conn, image_path, %{source: image["source"]}), 422)["errors"]["source"]
    assert json_response(patch(conn, image_path, %{source: "Ubuntu:Latest"}), 422)["errors"]["source"]
    assert json_response(patch(conn, "#{path}/invalid", %{source: new_source}), 404)

    updated = json_response(patch(conn, image_path, %{source: new_source}), 202)
    assert updated["id"] == image["id"]
    assert updated["source"] == image["source"]
    assert %{"source" => ^new_source, "state" => "queued"} = updated["pending_update"]
    assert json_response(get(conn, path), 200) == %{"images" => [updated]}

    assert json_response(patch(conn, image_path, %{source: String.replace(image["source"], "ab", "cd")}), 409)
    assert [_] = Images.list(account)
  end

  test "logs who changes an image's source", %{conn: conn, path: path, account: account, user: user} do
    stub(Tuist.Environment, :account_image_builder, fn ->
      "ghcr.io/tuist/tuist-sandbox-template@sha256:#{String.duplicate("b", 64)}"
    end)

    image = json_response(post(conn, path, @attrs), 201)
    new_source = "ghcr.io/example/image@sha256:#{String.duplicate("12", 32)}"
    Logger.put_module_level(Images, :info)
    on_exit(fn -> Logger.delete_module_level(Images) end)

    log =
      ExUnit.CaptureLog.capture_log([level: :info], fn ->
        json_response(patch(conn, "#{path}/#{image["id"]}", %{source: new_source}), 202)
      end)

    assert log =~ "images: update of image #{image["id"]} of account #{account.id} to #{new_source} by user #{user.id}"
  end

  test "lists versions and reports usage across them", %{conn: conn, path: path, account: account} do
    {:ok, image} = Images.register(account, @attrs)
    old_source = "docker.io/library/ubuntu@sha256:#{String.duplicate("ef", 32)}"
    old_build = Ecto.UUID.generate()
    build = Ecto.UUID.generate()

    image =
      image
      |> Ecto.Changeset.change(
        state: "converted",
        build_id: build,
        artifact: %{"sha256" => String.duplicate("cd", 32)}
      )
      |> Tuist.Repo.update!()

    for {source, template, build_id, days_ago} <- [
          {old_source, "img-#{String.duplicate("9a", 32)}", old_build, 5},
          {image.source, "img-#{String.duplicate("cd", 32)}", build, 1}
        ] do
      Tuist.Repo.insert!(%Tuist.Images.Version{
        image_id: image.id,
        account_id: account.id,
        source: source,
        sandbox_template: template,
        build_id: build_id,
        inserted_at: DateTime.add(DateTime.utc_now(:second), -days_ago, :day)
      })
    end

    for {source, days_ago, id} <- [{old_source, 3, 1}, {image.source, 0, 2}, {"docker.io/other@sha256:x", 0, 3}] do
      at = DateTime.add(DateTime.utc_now(:second), -days_ago, :day)

      Tuist.Repo.insert!(%Tuist.Runners.WorkflowJob{
        workflow_job_id: 880_000 + id,
        account_id: account.id,
        fleet_name: "images-test",
        status: "completed",
        runner_image: source,
        enqueued_at: DateTime.add(at, 0, :microsecond),
        inserted_at: at,
        updated_at: at
      })
    end

    image_path = "#{path}/#{image.id}"

    assert %{"versions" => [current, replaced]} = json_response(get(conn, "#{image_path}/versions"), 200)
    assert %{"source" => source, "current" => true, "build_id" => ^build} = current
    assert source == image.source
    assert %{"source" => ^old_source, "current" => false} = replaced

    usage = json_response(get(conn, "#{image_path}/usage"), 200)
    assert %{"days" => 14, "jobs" => 2, "sandboxes" => 0} = usage
    assert length(usage["daily"]) == 14
    assert List.last(usage["daily"])["jobs"] == 1
    assert usage["last_used_at"]

    assert %{"days" => 2, "jobs" => 1} = json_response(get(conn, "#{image_path}/usage?days=2"), 200)
    assert json_response(get(conn, "#{image_path}/usage?days=91"), 400)
    assert json_response(get(conn, "#{path}/invalid/versions"), 404)
  end

  test "lists an image's builds and reads one with its output", %{conn: conn, path: path, account: account} do
    image = json_response(post(conn, path, @attrs), 201)
    image_path = "#{path}/#{image["id"]}"
    assert %{"build_phase" => nil} = json_response(get(conn, image_path), 200)
    assert json_response(get(conn, "#{image_path}/builds"), 200) == %{"builds" => []}

    build =
      Tuist.Repo.insert!(%Tuist.Images.Build{
        build_id: Ecto.UUID.generate(),
        image_id: image["id"],
        account_id: account.id,
        kind: "update",
        dockerfile: "FROM ubuntu:24.04\nRUN false\n",
        state: "failed",
        build_error: "image_build_failed",
        log: "#5 [2/2] RUN false\n#5 ERROR: exit code: 1\n",
        requested_at: DateTime.utc_now(:second)
      })

    assert %{"builds" => [listed]} = json_response(get(conn, "#{image_path}/builds"), 200)
    assert %{"kind" => "update", "state" => "failed", "build_error" => "image_build_failed"} = listed
    refute Map.has_key?(listed, "log")

    assert %{"build_id" => build_id, "log" => "#5 [2/2] RUN false\n#5 ERROR: exit code: 1\n"} =
             json_response(get(conn, "#{image_path}/builds/#{build.build_id}"), 200)

    assert build_id == build.build_id
    assert json_response(get(conn, "#{image_path}/builds/#{Ecto.UUID.generate()}"), 404)
    assert json_response(get(conn, "#{image_path}/builds/not-a-uuid"), 404)
  end

  test "organization administrators can manage images but ordinary members cannot", %{conn: conn, user: user} do
    organization = AccountsFixtures.organization_fixture(creator: user)
    path = "/api/accounts/#{organization.account.name}/images"
    image = json_response(post(conn, path, @attrs), 201)
    member = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(member, organization, role: :user)
    # Managing organization settings doesn't include images.
    AccountsFixtures.grant_role_permissions(organization, :user, ["account:organization:write"])
    member_conn = TuistWeb.Authentication.put_current_user(conn, member)

    for response <- [
          get(member_conn, path),
          get(member_conn, "#{path}/#{image["id"]}"),
          post(member_conn, path, @attrs),
          patch(member_conn, "#{path}/#{image["id"]}", %{source: @attrs.source}),
          delete(member_conn, "#{path}/#{image["id"]}")
        ] do
      assert json_response(response, 403)
    end
  end

  test "outsiders and unauthenticated callers cannot access the catalog", %{conn: conn, path: path} do
    outsider = AccountsFixtures.user_fixture()
    assert conn |> TuistWeb.Authentication.put_current_user(outsider) |> get(path) |> json_response(403)
    assert build_conn() |> get(path) |> json_response(401)
  end

  test "CI and sandbox account tokens cannot register or enumerate images", %{account: account, path: path} do
    {:ok, {_record, token}} =
      Accounts.create_account_token(%{
        account: account,
        scopes: ["account:cache:read", "account:cache:write", "account:sandboxes:write"],
        name: "image-test",
        all_projects: true
      })

    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer #{token}")
      |> put_req_header("content-type", "application/json")

    assert json_response(get(conn, path), 403)
    assert json_response(post(conn, path, @attrs), 403)
    assert Images.list(account) == []
  end
end
