defmodule Tuist.ReleaseIndex.Hex do
  @moduledoc false

  alias Tuist.KeyValueStore
  alias Tuist.ReleaseIndex
  alias Tuist.ReleaseIndex.HTTP

  @repo "https://repo.hex.pm"
  # Hex's registry RSA key (https://hex.pm/docs/public_keys). Never fetch a key
  # alongside the document it authenticates.
  @public_key """
  -----BEGIN PUBLIC KEY-----
  MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEApqREcFDt5vV21JVe2QNB
  Edvzk6w36aNFhVGWN5toNJRjRJ6m4hIuG4KaXtDWVLjnvct6MYMfqhC79HAGwyF+
  IqR6Q6a5bbFSsImgBJwz1oadoVKD6ZNetAuCIK84cjMrEFRkELtEIPNHblCzUkkM
  3rS9+DPlnfG8hBvGi6tvQIuZmXGCxF/73hU0/MyGhbmEjIKRtG6b0sJYKelRLTPW
  XgK7s5pESgiwf2YC/2MGDXjAJfpfCd0RpLdvd4eRiXtVlE9qO9bND94E7PgQ/xqZ
  J1i2xWFndWa6nfFnRxZmCStCOZWYYPlaxr+FZceFbpMwzTNs4g3d4tLNUcbKAIH4
  0wIDAQAB
  -----END PUBLIC KEY-----
  """

  def fetch do
    previous = snapshot()
    headers = if previous["etag"], do: [{"if-none-match", previous["etag"]}], else: []

    case HTTP.get(@repo <> "/versions", headers) do
      {:ok, %{status: 304}} -> :unchanged
      {:ok, %{status: 200} = response} -> changes(response, previous["fingerprints"], @public_key)
      {:ok, %{status: status}} -> {:error, {:http_status, status}}
      {:error, _} = error -> error
    end
  end

  @doc false
  def changes(response, previous, key) do
    with {:ok, %{packages: packages}} <- :hex_registry.unpack_versions(response.body, "hexpm", key) do
      fingerprints = Map.new(packages, &{&1.name, fingerprint(&1)})
      names = for {name, hash} <- fingerprints, previous[name] != hash, do: name
      etag = response |> Req.Response.get_header("etag") |> List.first()
      removed = for name <- Map.keys(previous), not Map.has_key?(fingerprints, name), do: name
      {:ok, names ++ removed, JSON.encode!(%{etag: etag, fingerprints: fingerprints})}
    end
  rescue
    ErlangError -> {:error, :invalid_registry}
  end

  defp fingerprint(package) do
    digest = :crypto.hash(:sha256, :erlang.term_to_binary({package.versions, package.retired}))
    Base.encode64(binary_part(digest, 0, 16), padding: false)
  end

  defp snapshot do
    case ReleaseIndex.snapshot("hex") do
      nil -> %{"fingerprints" => %{}}
      cursor -> JSON.decode!(cursor)
    end
  end

  # A single reference-counted binary avoids copying a registry-sized map from
  # Cachex for each lookup. A miss can race another replica publishing a feed.
  def public?(name) do
    Regex.match?(~r/\A[a-zA-Z0-9_]+\z/, name) and
      (String.contains?(public_names(), "\n#{name}\n") or Map.has_key?(snapshot()["fingerprints"], name))
  end

  defp public_names do
    KeyValueStore.get_or_update(:hex_public_names, [ttl: to_timeout(minute: 1)], fn ->
      names = Map.keys(snapshot()["fingerprints"])
      "\n" <> Enum.join(names, "\n") <> "\n"
    end)
  end

  def releases(name) do
    if public?(name) do
      case HTTP.get(@repo <> "/packages/" <> name, []) do
        {:ok, %{status: 200, body: body}} -> decode_package(body, name, @public_key)
        {:ok, %{status: status}} -> {:error, {:http_status, status}}
        {:error, :not_found} -> {:error, :pending}
        {:error, _} = error -> error
      end
    else
      {:error, :not_found}
    end
  end

  @doc false
  def decode_package(body, name, key) do
    with {:ok, %{releases: releases}} <- :hex_registry.unpack_package(body, "hexpm", name, key) do
      releases = Enum.reject(releases, &Map.has_key?(&1, :retired))
      dates = for %{version: v, published_at: %{seconds: s}} <- releases, is_integer(s), into: %{}, do: {v, s}
      if map_size(dates) == length(releases), do: {:ok, dates}, else: {:error, :missing_published_at}
    end
  rescue
    ErlangError -> {:error, :invalid_registry}
  end
end
