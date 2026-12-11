defmodule TuistWeb.RateLimit.AgentAuth do
  @moduledoc false

  alias TuistWeb.RateLimit

  require Logger

  @ip_limit 60
  @subject_limit 20
  @window_seconds 60 * 60
  @registration_limits %{
    anonymous: %{ip: 5, service: 100},
    identity_assertion: %{ip: 60, service: 1000},
    service_auth: %{ip: 60, service: 1000}
  }

  def hit_registration(conn, registration_type) when is_map_key(@registration_limits, registration_type) do
    limits = Map.fetch!(@registration_limits, registration_type)

    with {:allow, _count} <- maybe_hit(registration_ip_key(conn, registration_type), limits.ip),
         {:allow, _count} <- maybe_hit("agent_auth:service:#{registration_type}", limits.service) do
      {:allow, 1}
    else
      {:deny, _limit} = deny -> deny
    end
  rescue
    error -> deny_on_failure(error)
  end

  def hit(conn, subject \\ nil) do
    with {:allow, _count} <- maybe_hit("agent_auth:ip:#{TuistWeb.RemoteIp.get(conn)}", @ip_limit),
         {:allow, _count} <- maybe_hit(subject_key(subject), @subject_limit) do
      {:allow, 1}
    else
      {:deny, _limit} = deny -> deny
    end
  rescue
    error -> deny_on_failure(error)
  end

  # These limits guard credential guessing, so a failed check refuses the request
  # instead of admitting it. Log only the error type: keys hold addresses and
  # email digests.
  defp deny_on_failure(error) do
    Logger.error("Agent authentication rate limit check failed (#{inspect(error.__struct__)}); denying the request")
    {:deny, @window_seconds * 1000}
  end

  defp maybe_hit(nil, _limit), do: {:allow, 1}

  defp maybe_hit(key, limit) do
    RateLimit.hit(
      key,
      algorithm: :token_bucket,
      refill_rate: limit / @window_seconds,
      capacity: limit
    )
  end

  defp registration_ip_key(conn, registration_type) do
    case TuistWeb.RemoteIp.get(conn) do
      ip when is_binary(ip) and ip != "" -> "agent_auth:registration:#{registration_type}:ip:#{ip}"
      _ -> nil
    end
  end

  defp subject_key(nil), do: nil

  defp subject_key(subject) when is_binary(subject) do
    digest =
      subject
      |> String.trim()
      |> String.downcase()
      |> then(&:crypto.hash(:sha256, &1))
      |> Base.encode16(case: :lower)

    "agent_auth:subject:#{digest}"
  end

  # A malformed body (an email that is a map or a number) still counts against
  # the address limit, and the controller rejects it as invalid.
  defp subject_key(_subject), do: nil
end
