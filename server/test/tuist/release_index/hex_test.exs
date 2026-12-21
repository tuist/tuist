defmodule Tuist.ReleaseIndex.HexTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  alias Tuist.KeyValueStore
  alias Tuist.ReleaseIndex.Hex

  setup_all do
    private = :public_key.generate_key({:rsa, 2048, 65_537})
    %{private: private, public: {:RSAPublicKey, elem(private, 2), elem(private, 3)}}
  end

  test "diffs signed versions and retirements without requesting package metadata", keys do
    initial = versions(keys.private, [package("a"), package("b"), package("c")])
    assert {:ok, names, cursor} = Hex.changes(initial, %{}, keys.public)
    assert Enum.sort(names) == ~w(a b c)
    assert %{"etag" => "v1", "fingerprints" => previous} = JSON.decode!(cursor)
    assert {:ok, [], _} = Hex.changes(initial, previous, keys.public)

    next =
      versions(keys.private, [
        package("a"),
        %{package("b") | retired: [0]},
        %{package("c") | versions: ["1.0.1"]},
        package("d")
      ])

    assert {:ok, changed, _} = Hex.changes(next, previous, keys.public)
    assert Enum.sort(changed) == ~w(b c d)
  end

  test "rejects invalid signatures, corrupt payloads and other registries", keys do
    other = :public_key.generate_key({:rsa, 2048, 65_537})
    assert {:error, :bad_signature} = Hex.changes(versions(other, [package("a")]), %{}, keys.public)
    assert {:error, :invalid_registry} = Hex.changes(%Req.Response{body: "bad"}, %{}, keys.public)
    assert {:error, :bad_repo_name} = Hex.changes(versions(keys.private, [], "other"), %{}, keys.public)
  end

  test "reads signed publication seconds only for the requested package", keys do
    release = %{version: "1.2.3", inner_checksum: <<0::256>>, published_at: %{seconds: 1_700_000_000, nanos: 123}}
    retired = Map.merge(release, %{version: "2.0.0", retired: %{reason: :RETIRED_DEPRECATED}})
    package = %{repository: "hexpm", name: "a", releases: [release, retired]}
    body = :hex_registry.build_package(package, keys.private)
    assert {:ok, %{"1.2.3" => 1_700_000_000}} = Hex.decode_package(body, "a", keys.public)
    assert {:error, :bad_repo_name} = Hex.decode_package(body, "b", keys.public)

    incomplete = :hex_registry.build_package(%{package | releases: [Map.delete(release, :published_at)]}, keys.private)
    assert {:error, :missing_published_at} = Hex.decode_package(incomplete, "a", keys.public)
  end

  test "only exact public names are eligible for outbound requests" do
    stub(KeyValueStore, :get_or_update, fn :hex_public_names, _, _ -> "\na\nabc\n" end)
    assert Hex.public?("a")
    assert Hex.public?("abc")
    refute Hex.public?("a\nabc")
    assert {:error, :not_found} = Hex.releases("ab")
    assert {:error, :not_found} = Hex.releases("private")
  end

  defp versions(private, packages, repo \\ "hexpm") do
    body = :hex_registry.build_versions(%{repository: repo, packages: packages}, private)
    Req.Response.new(body: body, headers: [{"etag", "v1"}])
  end

  defp package(name), do: %{name: name, versions: ["1.0.0"], retired: []}
end
