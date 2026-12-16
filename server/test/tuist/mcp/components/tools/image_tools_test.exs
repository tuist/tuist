defmodule Tuist.MCP.Components.Tools.ImageToolsTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  alias Tuist.Accounts
  alias Tuist.Environment
  alias Tuist.Images
  alias Tuist.MCP.Components.Tools.BuildAccountImage
  alias Tuist.MCP.Components.Tools.DeleteAccountImage
  alias Tuist.MCP.Components.Tools.GetAccountImage
  alias Tuist.MCP.Components.Tools.GetAccountImageUsage
  alias Tuist.MCP.Components.Tools.ListAccountImages
  alias Tuist.MCP.Components.Tools.ListAccountImageVersions
  alias Tuist.MCP.Components.Tools.RegisterAccountImage
  alias Tuist.MCP.Components.Tools.UpdateAccountImage
  alias Tuist.MCP.Components.Tools.UpdateRunnerProfile
  alias Tuist.Runners.Profiles
  alias TuistTestSupport.Fixtures.AccountsFixtures

  @source "docker.io/library/ubuntu@sha256:#{String.duplicate("ab", 32)}"

  setup do
    admin = AccountsFixtures.user_fixture(preload: [:account])
    organization = AccountsFixtures.organization_fixture(creator: admin, preload: [:account])
    member = AccountsFixtures.user_fixture(preload: [:account])
    Accounts.add_user_to_organization(member, organization, role: :user)

    %{admin: admin, member: member, account: organization.account, handle: organization.account.name}
  end

  defp user_conn(user), do: %Plug.Conn{assigns: %{current_user: user}}
  defp error_text(%{"isError" => true, "content" => [%{"text" => text}]}), do: text

  test "an admin registers, reads, lists and deletes an image", %{admin: admin, account: account, handle: handle} do
    registered =
      RegisterAccountImage.call(user_conn(admin), %{"account_handle" => handle, "name" => "ubuntu", "source" => @source})

    refute registered["isError"]
    assert %{"id" => id, "state" => "registered", "sandbox_template" => nil} = registered["structuredContent"]

    args = %{"account_handle" => handle, "image_id" => id}
    assert GetAccountImage.call(user_conn(admin), args)["structuredContent"] == registered["structuredContent"]

    assert [%{"id" => ^id}] =
             ListAccountImages.call(user_conn(admin), %{"account_handle" => handle})["structuredContent"]["images"]

    assert DeleteAccountImage.call(user_conn(admin), args)["structuredContent"] == %{"deleted" => true}
    assert Images.list(account) == []
    assert error_text(GetAccountImage.call(user_conn(admin), args)) == "Image not found."
  end

  test "reports an invalid source and a missing builder", %{admin: admin, account: account, handle: handle} do
    invalid =
      RegisterAccountImage.call(user_conn(admin), %{
        "account_handle" => handle,
        "name" => "ubuntu",
        "source" => "Ubuntu:Latest"
      })

    assert error_text(invalid) =~ "source"

    {:ok, image} = Images.register(account, %{name: "ubuntu", source: @source})
    stub(Environment, :account_image_builder, fn -> nil end)

    assert error_text(BuildAccountImage.call(user_conn(admin), %{"account_handle" => handle, "image_id" => image.id})) ==
             "Image builds are not enabled."
  end

  test "an admin updates an image's source and sees it pending", %{admin: admin, account: account, handle: handle} do
    stub(Environment, :account_image_builder, fn ->
      "ghcr.io/tuist/tuist-sandbox-template@sha256:#{String.duplicate("b", 64)}"
    end)

    {:ok, image} = Images.register(account, %{name: "ubuntu", source: @source})
    args = %{"account_handle" => handle, "image_id" => image.id}
    new_source = "ghcr.io/example/image@sha256:#{String.duplicate("12", 32)}"

    assert error_text(UpdateAccountImage.call(user_conn(admin), Map.put(args, "source", @source))) =~ "source"

    updated = UpdateAccountImage.call(user_conn(admin), Map.put(args, "source", new_source))["structuredContent"]
    assert %{"id" => id, "source" => @source, "pending_update" => %{"source" => ^new_source}} = updated
    assert id == image.id

    assert [%{"pending_update" => %{"state" => "queued"}}] =
             ListAccountImages.call(user_conn(admin), %{"account_handle" => handle})["structuredContent"]["images"]
  end

  test "lists an image's versions and reports its usage", %{admin: admin, account: account, handle: handle} do
    {:ok, image} = Images.register(account, %{name: "ubuntu", source: @source})
    build = Ecto.UUID.generate()

    image
    |> Ecto.Changeset.change(state: "converted", build_id: build, artifact: %{"sha256" => String.duplicate("cd", 32)})
    |> Tuist.Repo.update!()

    Tuist.Repo.insert!(%Tuist.Images.Version{
      image_id: image.id,
      account_id: account.id,
      source: @source,
      sandbox_template: "img-#{String.duplicate("cd", 32)}",
      build_id: build,
      inserted_at: DateTime.utc_now(:second)
    })

    args = %{"account_handle" => handle, "image_id" => image.id}

    assert %{"versions" => [%{"source" => @source, "current" => true}]} =
             ListAccountImageVersions.call(user_conn(admin), args)["structuredContent"]

    assert %{"days" => 3, "jobs" => 0, "last_used_at" => nil, "daily" => daily} =
             GetAccountImageUsage.call(user_conn(admin), Map.put(args, "days", 3))["structuredContent"]

    assert length(daily) == 3
    assert error_text(GetAccountImageUsage.call(user_conn(admin), Map.put(args, "days", 0))) =~ "schema"
  end

  test "members and other accounts' images are refused", %{member: member, admin: admin, handle: handle} do
    assert error_text(ListAccountImages.call(user_conn(member), %{"account_handle" => handle})) =~ "do not have access"

    {:ok, foreign} = Images.register(AccountsFixtures.user_fixture().account, %{name: "ubuntu", source: @source})

    assert error_text(GetAccountImage.call(user_conn(admin), %{"account_handle" => handle, "image_id" => foreign.id})) ==
             "Image not found."
  end

  test "requires the account_images flag on production", %{admin: admin, account: account, handle: handle} do
    stub(Environment, :env, fn -> :prod end)

    assert error_text(ListAccountImages.call(user_conn(admin), %{"account_handle" => handle})) =~ "early access"

    FunWithFlags.enable(:account_images, for_actor: account)
    refute ListAccountImages.call(user_conn(admin), %{"account_handle" => handle})["isError"]
  end

  test "a profile can't select an image while the account's flag is off", %{account: account} do
    stub(Environment, :runner_linux_image_pools?, fn -> true end)
    stub(Environment, :env, fn -> :prod end)
    {:ok, image} = Images.register(account, %{name: "ubuntu", source: @source})
    image |> Ecto.Changeset.change(state: "converted") |> Tuist.Repo.update!()

    attrs = %{name: "imaged", platform: "linux", vcpus: 2, memory_gb: 8, account_image_id: image.id}
    assert {:error, changeset} = Profiles.create(account, attrs)
    assert "account images are not enabled for this account" in Tuist.Ecto.Utils.errors_on(changeset).account_image_id

    FunWithFlags.enable(:account_images, for_actor: account)
    assert {:ok, profile} = Profiles.create(account, attrs)
    assert profile.account_image_id == image.id
  end

  test "update_runner_profile sets and clears the image", %{admin: admin, account: account, handle: handle} do
    stub(Environment, :runner_linux_image_pools?, fn -> true end)
    {:ok, image} = Images.register(account, %{name: "ubuntu", source: @source})
    image |> Ecto.Changeset.change(state: "converted") |> Tuist.Repo.update!()
    {:ok, profile} = Profiles.create(account, %{name: "imaged", platform: "linux", vcpus: 2, memory_gb: 8})

    args = %{"account_handle" => handle, "profile_name" => profile.name}
    set = UpdateRunnerProfile.call(user_conn(admin), Map.put(args, "account_image_id", image.id))
    assert set["structuredContent"]["account_image_id"] == image.id

    cleared = UpdateRunnerProfile.call(user_conn(admin), Map.put(args, "account_image_id", nil))
    assert cleared["structuredContent"]["account_image_id"] == nil
  end
end
