defmodule Tuist.ThreatIndicators do
  @moduledoc """
  Configurable, log-only threat fingerprint detection.

  A match logs `threat indicator observed` with a bounded `threat_indicator`
  kind, never the raw attacker-supplied value. Pulse alerts on that line
  (`infra/helm/k8s-monitoring/threat-indicator-alert-rules.json`). Nothing is
  blocked here: the edge rule in `infra/flux/cloudflare-config/` does that,
  and names alone are too weak to refuse a sign-up.

  Rules come from the runtime `:tuist, :threat_indicator_rules` configuration
  through `Tuist.Environment`. Each field has ordered `{label, matcher}` pairs:
  a compiled regex or a list of lowercase exact values. Labels use lowercase
  letters and underscores so Pulse can extract the bounded `field:label` kind.
  ARTEX is the initial rule set in `config/config.exs`; adding another rule
  needs no matcher or alert-query changes. Rules are trusted operator config,
  never supplied by requests. Configuration must converge on all replicas.
  """

  require Logger

  @doc "Indicator kinds for one HTTP request; empty when nothing matches."
  def request_indicators(user_agent, path, address) do
    rules = Tuist.Environment.threat_indicator_rules()

    Enum.flat_map([user_agent: user_agent, path: path, address: address], fn {field, value} ->
      indicators(rules, field, value)
    end)
  end

  @doc "Indicator kind for an account, organization or project name, or nil."
  def name_indicator(name) do
    Tuist.Environment.threat_indicator_rules() |> indicators(:name, name) |> List.first()
  end

  @doc "Indicator kind for a sign-up email, or nil."
  def email_indicator(email) do
    Tuist.Environment.threat_indicator_rules() |> indicators(:email, email) |> List.first()
  end

  defp indicators(rules, field, value) when is_binary(value) do
    for {label, matcher} <- Keyword.get(rules, field, []), matches?(matcher, value) do
      "#{field}:#{label}"
    end
  end

  defp indicators(_rules, _field, _value), do: []

  defp matches?(%Regex{} = pattern, value), do: Regex.match?(pattern, value)
  defp matches?(values, value) when is_list(values), do: String.downcase(value) in values

  @doc """
  A stable pseudonym for a sign-in email, so Pulse can count distinct
  usernames tried from one address without logging the addresses themselves.
  Keyed with the server secret so it cannot be reversed from a list of
  known emails.
  """
  def principal(email) when is_binary(email) do
    # Without a secret the pseudonym could be reversed by hashing a list of
    # known emails, so log none rather than an unkeyed one.
    case Tuist.Environment.secret_key_base() do
      secret when is_binary(secret) and secret != "" ->
        # A key derived for this purpose only, not the session-signing secret.
        key = :crypto.mac(:hmac, :sha256, secret, "tuist auth principal")

        :hmac
        |> :crypto.mac(:sha256, key, email |> String.trim() |> String.downcase())
        |> binary_part(0, 8)
        |> Base.encode16(case: :lower)

      _ ->
        nil
    end
  end

  def principal(_email), do: nil

  @doc """
  The address when it parses as an IP, else nil. Off the Cloudflare path the
  client address falls back to the first `X-Forwarded-For` entry, which the
  client controls; logging only real addresses keeps that from writing
  arbitrary text into the fields alerts group by.
  """
  def client_address(address) when is_binary(address) do
    case :inet.parse_address(String.to_charlist(address)) do
      {:ok, _ip} -> address
      {:error, _reason} -> nil
    end
  end

  def client_address(_address), do: nil

  @doc "Logs every indicator kind with the given metadata."
  def observed(indicators, metadata \\ []) do
    for indicator <- List.wrap(indicators), indicator do
      Logger.warning("threat indicator observed", [threat_indicator: indicator] ++ metadata)
    end

    :ok
  end
end
