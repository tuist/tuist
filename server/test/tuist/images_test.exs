defmodule Tuist.ImagesTest do
  use TuistTestSupport.Cases.DataCase, async: true

  alias Tuist.Images
  alias Tuist.Images.Image
  alias TuistTestSupport.Fixtures.AccountsFixtures

  @digest String.duplicate("a1", 32)
  @source "docker.io/library/ubuntu@sha256:#{@digest}"
  @attrs %{name: "ubuntu", source: @source}

  setup do
    %{account: AccountsFixtures.user_fixture().account}
  end

  test "registers immutable, account-owned sources and replays without changing identity", %{account: account} do
    other = AccountsFixtures.user_fixture().account

    assert {:ok, image} = Images.register(account, Map.merge(@attrs, %{account_id: other.id, state: "ready"}))
    assert image.account_id == account.id
    assert image.state == "registered"
    assert image.target_platform == "linux/amd64"
    assert {:ok, ^image} = Images.register(account, @attrs)
    assert {:ok, ^image} = Images.get(account, image.id)

    assert {:error, changeset} = Images.register(account, %{@attrs | source: "ghcr.io/example/guest@sha256:#{@digest}"})
    assert errors_on(changeset).name == ["already refers to a different source"]
    assert {:ok, ^image} = Images.get(account, image.id)

    assert {:ok, other_image} = Images.register(other, @attrs)
    refute image.id == other_image.id
    assert Images.list(account) == [image]
    assert Images.get(other, image.id) == {:error, :not_found}
    assert Images.delete(other, image.id) == {:error, :not_found}
    assert :ok = Images.delete(account, image.id)
    assert Images.get(account, image.id) == {:error, :not_found}
    assert Images.list(other) == [other_image]
  end

  test "requires explicit registries, namespaces and SHA-256 digests", %{account: account} do
    for source <- [
          "ghcr.io/example/guest@sha256:#{@digest}",
          "ghcr.io/example/nested/build__tools-v2.0@sha256:#{@digest}",
          @source
        ] do
      assert {:ok, image} = Images.register(account, %{@attrs | source: source})
      assert image.source == source
      assert :ok = Images.delete(account, image.id)
    end

    for source <- [
          "ubuntu",
          "ubuntu:24.04",
          "docker.io/library/ubuntu:latest",
          "docker.io/library/ubuntu:24.04@sha256:#{@digest}",
          "docker.io/ubuntu@sha256:#{@digest}",
          "ghcr.io/../ubuntu@sha256:#{@digest}",
          "ghcr.io/example//ubuntu@sha256:#{@digest}",
          "ghcr.io/Example/ubuntu@sha256:#{@digest}",
          "ghcr.io/example/ubuntu@sha256:#{String.duplicate("a", 63)}",
          "ghcr.io/example/ubuntu@sha256:#{String.duplicate("A", 64)}",
          "ghcr.io/example/ubuntu@sha512:#{String.duplicate("a", 128)}",
          "localhost/example/ubuntu@sha256:#{@digest}",
          "127.0.0.1/example/ubuntu@sha256:#{@digest}",
          "ghcr.io.evil.example/example/ubuntu@sha256:#{@digest}",
          "ghcr.io:443/example/ubuntu@sha256:#{@digest}",
          "https://#{@source}",
          "user:password@#{@source}",
          "#{@source}?token=test",
          "#{@source}#fragment",
          "#{@source}\n",
          " #{@source}",
          "docker.io/library/#{String.duplicate("a", 430)}@sha256:#{@digest}"
        ] do
      assert {:error, changeset} = Images.register(account, %{@attrs | source: source})
      assert errors_on(changeset)[:source], source
    end

    assert Images.list(account) == []
  end

  test "bounds names and refuses other build platforms", %{account: account} do
    for name <- [
          "",
          "Uppercase",
          "-leading",
          "trailing-",
          "two--hyphens",
          "../image",
          "image\n",
          String.duplicate("a", 33)
        ] do
      assert {:error, changeset} = Images.register(account, %{@attrs | name: name})
      assert errors_on(changeset)[:name]
    end

    for platform <- ["linux/arm64", "darwin/arm64", "windows/amd64", nil] do
      assert {:error, changeset} = Images.register(account, Map.put(@attrs, :target_platform, platform))
      assert errors_on(changeset)[:target_platform]
    end

    assert {:ok, _} = Images.register(account, %{@attrs | name: String.duplicate("a", 32)})
    assert Images.get(account, "bad-id") == {:error, :not_found}
    assert Images.delete(account, "bad-id") == {:error, :not_found}
  end

  test "caps registrations without refusing a replay at the cap, and frees deleted slots", %{account: account} do
    for index <- 1..20 do
      assert {:ok, _} = Images.register(account, %{@attrs | name: "image-#{index}"})
    end

    assert {:error, changeset} = Images.register(account, @attrs)
    assert errors_on(changeset).name == ["cannot exceed 20 images per account"]
    assert {:ok, image} = Images.register(account, %{@attrs | name: "image-1"})
    assert :ok = Images.delete(account, image.id)
    assert {:ok, _} = Images.register(account, @attrs)
    assert length(Images.list(account)) == 20
  end

  test "a converted image runs only as its own account's sandbox template", %{account: account} do
    other = AccountsFixtures.user_fixture().account
    sha256 = String.duplicate("b2", 32)
    {:ok, image} = Images.register(account, @attrs)
    template = "img-" <> sha256

    assert Images.sandbox_template(image) == nil
    assert Images.runnable(account, template) == {:error, :not_found}

    image = image |> Ecto.Changeset.change(state: "converted", artifact: %{"sha256" => sha256}) |> Repo.update!()
    {:ok, other_image} = Images.register(other, @attrs)

    assert Images.sandbox_template(image) == template
    assert Images.sandbox_template?(template)
    refute Images.sandbox_template?("ci")
    assert {:ok, %Image{id: id}} = Images.runnable(account, template)
    assert id == image.id
    assert Images.runnable(other, template) == {:error, :not_found}
    assert Images.sandbox_template(other_image) == nil
    assert Images.runnable(account, "img-" <> String.upcase(sha256)) == {:error, :not_found}
    assert Images.runnable(account, "img-" <> binary_part(sha256, 0, 12)) == {:error, :not_found}

    image |> Ecto.Changeset.change(state: "expired") |> Repo.update!()
    assert Images.runnable(account, template) == {:error, :not_found}
  end

  test "an image a runner profile runs cannot be deleted until the profile drops it", %{account: account} do
    {:ok, image} = Images.register(account, @attrs)
    image = image |> Ecto.Changeset.change(state: "converted") |> Repo.update!()

    profile =
      Repo.insert!(%Tuist.Runners.Profile{
        account_id: account.id,
        name: "custom",
        platform: :linux,
        vcpus: 4,
        memory_gb: 16,
        account_image_id: image.id
      })

    assert Images.delete(account, image.id) == {:error, :in_use}
    assert Repo.get(Image, image.id)

    profile |> Ecto.Changeset.change(account_image_id: nil) |> Repo.update!()
    assert :ok = Images.delete(account, image.id)
  end

  test "account deletion removes registrations", %{account: account} do
    assert {:ok, image} = Images.register(account, @attrs)
    Repo.delete!(account)
    refute Repo.get(Image, image.id)
  end
end
