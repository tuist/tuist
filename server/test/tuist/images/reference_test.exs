defmodule Tuist.Images.ReferenceTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  alias Tuist.Images
  alias Tuist.Images.Reference
  alias TuistTestSupport.Fixtures.AccountsFixtures

  @index_digest "sha256:" <> String.duplicate("c3", 32)
  @newer_digest "sha256:" <> String.duplicate("d4", 32)

  # A registry that serves `digests` for successive manifest HEADs, recording
  # what it was asked.
  defp stub_registry(digests, status \\ 200) do
    {:ok, served} = Agent.start_link(fn -> digests end)
    test = self()

    stub(Req, :get, fn url, opts ->
      send(test, {:token, url, opts[:params]})
      {:ok, %Req.Response{status: 200, body: %{"token" => "anonymous"}}}
    end)

    stub(Req, :head, fn url, opts ->
      send(test, {:manifest, url, opts[:headers]})
      digest = Agent.get_and_update(served, fn [d | rest] -> {d, if(rest == [], do: [d], else: rest)} end)
      response = %Req.Response{status: status}
      {:ok, if(status == 200, do: Req.Response.put_header(response, "docker-content-digest", digest), else: response)}
    end)
  end

  test "a digest-pinned reference passes through without a registry request" do
    reject(&Req.head/2)
    source = "ghcr.io/acme/tools@" <> @index_digest
    assert {:ok, %{source: ^source, source_ref: nil}} = Reference.pin(source)
  end

  test "a short Docker Hub name means library/ and latest" do
    stub_registry([@index_digest])

    assert {:ok, %{source: "docker.io/library/ubuntu@" <> @index_digest, source_ref: "docker.io/library/ubuntu:latest"}} =
             Reference.pin("ubuntu")

    assert_received {:token, "https://auth.docker.io/token", params}
    assert params[:scope] == "repository:library/ubuntu:pull"
    assert_received {:manifest, "https://registry-1.docker.io/v2/library/ubuntu/manifests/latest", headers}
    {_, accept} = List.keyfind(headers, "accept", 0)
    # An index digest, which the builder and runners narrow to linux/amd64.
    assert accept =~ "application/vnd.oci.image.index.v1+json"
  end

  test "a ghcr.io tag resolves at ghcr.io and needs an owner" do
    stub_registry([@index_digest])

    assert {:ok, %{source: "ghcr.io/acme/tools@" <> @index_digest, source_ref: "ghcr.io/acme/tools:v2.1"}} =
             Reference.pin("ghcr.io/acme/tools:v2.1")

    assert_received {:manifest, "https://ghcr.io/v2/acme/tools/manifests/v2.1", _}
    assert {:error, message} = Reference.pin("ghcr.io/tools:v2")
    assert message =~ "needs an owner"
  end

  test "a missing tag names itself" do
    stub_registry([nil], 404)
    assert {:error, "docker.io/library/ubuntu:99.99 does not exist"} = Reference.pin("ubuntu:99.99")
  end

  test "registration pins a tag, and an update without a source resolves it again" do
    account = AccountsFixtures.user_fixture().account
    stub_registry([@index_digest, @index_digest, @newer_digest])

    stub(Tuist.Environment, :account_image_builder, fn ->
      "ghcr.io/tuist/tuist-sandbox-template@sha256:" <> String.duplicate("b", 64)
    end)

    assert {:ok, image} = Images.register(account, %{name: "ubuntu", source: "ubuntu:24.04"})
    assert image.source == "docker.io/library/ubuntu@" <> @index_digest
    assert image.source_ref == "docker.io/library/ubuntu:24.04"
    assert Images.serialize(image).source_ref == "docker.io/library/ubuntu:24.04"

    # Updates replace a converted image's source; one that never converted is edited in place.
    image =
      image
      |> Ecto.Changeset.change(state: "converted", artifact: %{"sha256" => String.duplicate("c", 64)})
      |> Tuist.Repo.update!()

    # The tag still serves the same digest: nothing to update.
    assert {:error, changeset} = Images.update_source(account, image.id, %{source: ""}, account)
    assert errors_on(changeset)[:source] == ["is already this image's source"]

    # It moved: the update builds the new digest and keeps the tag.
    assert {:ok, _image} = Images.update_source(account, image.id, %{}, account)
    pending = Images.pending_update(image)
    assert pending.source == "docker.io/library/ubuntu@" <> @newer_digest
    assert pending.source_ref == "docker.io/library/ubuntu:24.04"
  end

  test "a tag that does not resolve is the source's only error" do
    account = AccountsFixtures.user_fixture().account
    stub_registry([nil], 401)

    assert {:error, changeset} = Images.register(account, %{name: "private", source: "ghcr.io/acme/private:1"})
    assert errors_on(changeset)[:source] == ["ghcr.io/acme/private is not anonymously pullable"]
  end
end
