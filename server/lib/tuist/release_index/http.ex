defmodule Tuist.ReleaseIndex.HTTP do
  @moduledoc "Shared admission and cooldowns for public package feeds."
  alias Tuist.Repo

  def get(url, headers \\ []) do
    provider =
      case URI.parse(url).host do
        "api.deps.dev" -> "deps.dev"
        host when host in ["repo.hex.pm", "hex.pm"] -> "hex"
      end

    with :ok <- admit(provider) do
      url
      |> Req.get(
        headers: [{"accept-encoding", "identity"}, {"user-agent", "Tuist/1.0"} | headers],
        redirect: false,
        retry: false,
        decode_body: false,
        compressed: false,
        receive_timeout: 5_000,
        connect_options: [timeout: 3_000],
        into: &collect/2
      )
      |> handle(provider)
    end
  end

  # One virtual clock per upstream, shared by all replicas. Permit a small burst
  # without allowing a minute boundary to double the provider's request budget.
  def admit(provider) do
    interval = Map.fetch!(%{"hex" => 1000, "deps.dev" => 250, "bazel" => 60_000}, provider)
    burst = if provider == "bazel", do: 1, else: 8

    result =
      Repo.query!(
        """
        INSERT INTO release_feeds AS f (provider, next_request_at)
        VALUES ($1, now() + $2 * interval '1 millisecond')
        ON CONFLICT (provider) DO UPDATE SET
          next_request_at = greatest(f.next_request_at, now()) + $2 * interval '1 millisecond'
        WHERE (f.blocked_until IS NULL OR f.blocked_until <= now())
          AND (f.next_request_at IS NULL OR f.next_request_at <= now() + $3 * interval '1 millisecond')
        """,
        [provider, interval, interval * (burst - 1)]
      )

    if result.num_rows == 1, do: :ok, else: {:error, :throttled}
  end

  defp handle({:ok, %{status: status} = response}, provider) when status in [200, 304, 404] do
    Repo.query!("UPDATE release_feeds SET failures = 0 WHERE provider = $1 AND failures > 0 AND blocked_until <= now()", [
      provider
    ])

    case response do
      %{status: 404} -> {:error, :not_found}
      %{body: :too_large} -> {:error, :too_large}
      _ -> {:ok, response}
    end
  end

  defp handle({:ok, %{status: status}}, _) when status in [400, 422], do: {:error, :invalid_package}

  defp handle(result, provider) do
    delay =
      case result do
        {:ok, response} -> retry_after(response)
        _ -> 0
      end

    Repo.query!(
      """
      UPDATE release_feeds SET failures = least(failures + 1, 8),
        blocked_until = greatest(blocked_until, now() +
          greatest($2 * interval '1 millisecond', (1 + random()) * (15 * power(2, failures)) * interval '1 second'))
      WHERE provider = $1 AND (blocked_until IS NULL OR blocked_until <= now() OR blocked_until < now() + $2 * interval '1 millisecond')
      """,
      [provider, delay]
    )

    {:error, :unavailable}
  end

  defp retry_after(response) do
    Req.Response.get_retry_after(response) || 0
  rescue
    ArgumentError -> 0
  end

  defp collect({:data, chunk}, {req, response}) do
    if byte_size(response.body) + byte_size(chunk) <= 4_194_304 do
      {:cont, {req, %{response | body: response.body <> chunk}}}
    else
      {:halt, {req, %{response | body: :too_large}}}
    end
  end
end
