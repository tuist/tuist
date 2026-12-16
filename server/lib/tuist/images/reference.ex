defmodule Tuist.Images.Reference do
  @moduledoc """
  Pins an image reference to a digest. A digest-pinned reference passes
  through unchanged; a tag (`docker.io/library/ubuntu:24.04`, or the short
  `ubuntu:24.04`, which means Docker Hub's `library/`) is resolved to the
  digest its registry serves for it now, with one anonymous manifest `HEAD`.
  The tag is kept so an update can resolve it again.

  Only docker.io and ghcr.io are asked, at fixed token endpoints, as the
  builder (`sbx-imagebuild -source`) pulls them. Nothing is downloaded beyond
  the manifest's headers, and no network call runs under a database lock.
  """

  @component "[a-z0-9]+(?:(?:[._]|__|-+)[a-z0-9]+)*"
  @digest_ref Regex.compile!("\\A(docker\\.io|ghcr\\.io)/(#{@component}(?:/#{@component})+)@sha256:[0-9a-f]{64}\\z")
  @tag_ref Regex.compile!(
             "\\A(?:(docker\\.io|ghcr\\.io)/)?(#{@component}(?:/#{@component})*)(?::([A-Za-z0-9_][A-Za-z0-9_.-]{0,127}))?\\z"
           )
  @accept Enum.join(
            [
              "application/vnd.oci.image.index.v1+json",
              "application/vnd.oci.image.manifest.v1+json",
              "application/vnd.docker.distribution.manifest.list.v2+json",
              "application/vnd.docker.distribution.manifest.v2+json"
            ],
            ", "
          )
  @timeouts [connect_options: [timeout: 5_000], receive_timeout: 10_000, retry: false, redirect: false]

  @doc """
  `{:ok, %{source: pinned, source_ref: tag_or_nil}}`, or `{:error, message}`
  naming why the reference could not be pinned. A malformed reference is
  returned as its own source, so the changeset reports it as before.
  """
  def pin(reference) when is_binary(reference) do
    cond do
      Regex.match?(@digest_ref, reference) ->
        {:ok, %{source: reference, source_ref: nil}}

      reference == "" or String.length(reference) > 512 ->
        {:ok, %{source: reference, source_ref: nil}}

      match = Regex.run(@tag_ref, reference) ->
        resolve(match)

      true ->
        {:ok, %{source: reference, source_ref: nil}}
    end
  end

  def pin(reference), do: {:ok, %{source: reference, source_ref: nil}}

  @doc "Whether `reference` is a tag `pin/1` resolves rather than a pinned digest."
  def tag?(reference) when is_binary(reference),
    do: not Regex.match?(@digest_ref, reference) and Regex.match?(@tag_ref, reference)

  def tag?(_reference), do: false

  defp resolve(match) do
    {host, repository, tag} =
      case match do
        [_, host, repository, tag] -> {host, repository, tag}
        [_, host, repository] -> {host, repository, "latest"}
      end

    host = if host == "", do: "docker.io", else: host

    repository =
      if host == "docker.io" and not String.contains?(repository, "/"), do: "library/" <> repository, else: repository

    if String.contains?(repository, "/") do
      canonical = "#{host}/#{repository}:#{tag}"

      with {:ok, token} <- token(host, repository),
           {:ok, digest} <- head_manifest(host, repository, tag, token) do
        {:ok, %{source: "#{host}/#{repository}@#{digest}", source_ref: canonical}}
      end
    else
      # ghcr.io has no implicit namespace.
      {:error, "#{host}/#{repository} needs an owner, such as ghcr.io/owner/#{repository}"}
    end
  end

  defp token_endpoint("docker.io"), do: {"https://auth.docker.io/token", "registry.docker.io"}
  defp token_endpoint("ghcr.io"), do: {"https://ghcr.io/token", "ghcr.io"}

  defp token(host, repository) do
    {url, service} = token_endpoint(host)

    case Req.get(url, [params: [service: service, scope: "repository:#{repository}:pull"]] ++ @timeouts) do
      {:ok, %Req.Response{status: 200, body: %{} = body}} ->
        anonymous_token(body["token"] || body["access_token"], host, repository)

      {:ok, %Req.Response{}} ->
        {:error, "#{host}/#{repository} is not anonymously pullable"}

      {:error, _} ->
        {:error, "#{host} could not be reached to resolve the tag; retry, or pin the image by digest"}
    end
  end

  defp head_manifest(host, repository, tag, token) do
    registry = if host == "docker.io", do: "registry-1.docker.io", else: host

    case Req.head(
           "https://#{registry}/v2/#{repository}/manifests/#{tag}",
           [headers: [{"accept", @accept}, {"authorization", "Bearer " <> token}]] ++ @timeouts
         ) do
      {:ok, %Req.Response{status: 200} = response} ->
        response |> Req.Response.get_header("docker-content-digest") |> digest(host, repository, tag)

      {:ok, %Req.Response{status: 404}} ->
        {:error, "#{host}/#{repository}:#{tag} does not exist"}

      {:ok, %Req.Response{status: status}} when status in [401, 403] ->
        {:error, "#{host}/#{repository} is not anonymously pullable"}

      {:ok, %Req.Response{status: status}} ->
        {:error, "#{host} answered HTTP #{status} resolving #{repository}:#{tag}"}

      {:error, _} ->
        {:error, "#{host} could not be reached to resolve the tag; retry, or pin the image by digest"}
    end
  end

  defp anonymous_token(token, _host, _repository) when is_binary(token) and token != "", do: {:ok, token}
  defp anonymous_token(_token, host, repository), do: {:error, "#{host} gave no anonymous pull token for #{repository}"}

  defp digest(["sha256:" <> hex = digest | _], host, repository, tag) do
    if Regex.match?(~r/\A[0-9a-f]{64}\z/, hex),
      do: {:ok, digest},
      else: {:error, "#{host} returned an invalid digest for #{repository}:#{tag}"}
  end

  defp digest(_header, host, repository, tag), do: {:error, "#{host} returned no digest for #{repository}:#{tag}"}
end
