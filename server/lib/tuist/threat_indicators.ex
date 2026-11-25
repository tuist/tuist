defmodule Tuist.ThreatIndicators do
  @moduledoc """
  Fingerprints of the ARTEX autonomous pentest platform, from the indicator
  table of Bitrise's incident report (https://bitrise.io/artex-incident-report,
  Nov 19, 2026).

  A match logs `threat indicator observed` with a bounded `threat_indicator`
  kind, never the raw attacker-supplied value. Pulse alerts on that line
  (`infra/helm/k8s-monitoring/threat-indicator-alert-rules.json`). Nothing is
  blocked here: the edge rule in `infra/flux/cloudflare-config/` does that,
  and names alone are too weak to refuse a sign-up.

  Only the report's exact labels match. Generic `*-probe/1.0` user agents
  (MCP census bots) and words such as "probe" inside ordinary names do not.
  """

  require Logger

  # Self-labelled "authorized pentest" scanner user agents (the report's
  # family regex). Their target name varies, so match the label, not the
  # whole string.
  @pentest_user_agent ~r/pentest-probe|authorized-pentest|authorized-security-research|research-readonly|research; read-only; pentest|\(authorized read-only/i
  # Web-fetch client of the agent SDK ARTEX is built on. Other agents send it
  # too, so it is a weaker signal kept as its own kind.
  @norma_user_agent ~r{\bnorma/0\.4\b}i
  # SSRF callback canaries named after task numbers (/_i6084_probe_missing).
  @canary_path ~r"/_i\d{3,5}_probe_[a-z_]+|/nope-\d{3,5}(?:/|$)"
  # Account, organization and project names in the intent-id style
  # (i871-probe, i1170certs, i3694canary), the throw-away probe accounts
  # (pentestprobe-1d2bf9, pentest-probe-v2-..., idor-probe-812) and the
  # pq/probe-numbered sign-up bursts (pqp390718, probe3196914374).
  # A letter must follow the digits (after an optional hyphen), so bare
  # numbers (i7000, email-derived i123) and x86 names (i386, i686-linux) do
  # not match.
  @intent_name ~r/^(?!i[3-6]86(?:-|$))i\d{3,5}-?[a-z][a-z-]{0,11}$/i
  @probe_name ~r/^(pentest-?prob|idor-probe)|^(pqprobe|pqp|probe)\d{6,10}$/i
  @probe_email ~r/^pentest-?prob[a-z0-9-]*@/i
  # Published actor identities and source addresses.
  @actor_names ["auwiqns"]
  @actor_emails ["wanyyj999@gmail.com"]
  @actor_addresses ["74.211.97.67", "118.100.234.120", "95.40.73.129"]

  @doc "Indicator kinds for one HTTP request; empty when nothing matches."
  def request_indicators(user_agent, path, address) do
    user_agent = user_agent || ""

    Enum.reject(
      [
        Regex.match?(@pentest_user_agent, user_agent) && "user_agent:pentest_label",
        Regex.match?(@norma_user_agent, user_agent) && "user_agent:norma",
        Regex.match?(@canary_path, path || "") && "path:canary",
        address in @actor_addresses && "address:actor"
      ],
      &(&1 == false)
    )
  end

  @doc "Indicator kind for an account, organization or project name, or nil."
  def name_indicator(name) when is_binary(name) do
    cond do
      String.downcase(name) in @actor_names -> "name:actor"
      Regex.match?(@intent_name, name) -> "name:intent_id"
      Regex.match?(@probe_name, name) -> "name:probe"
      true -> nil
    end
  end

  def name_indicator(_name), do: nil

  @doc "Indicator kind for a sign-up email, or nil."
  def email_indicator(email) when is_binary(email) do
    cond do
      String.downcase(email) in @actor_emails -> "email:actor"
      Regex.match?(@probe_email, email) -> "email:probe"
      true -> nil
    end
  end

  def email_indicator(_email), do: nil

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
