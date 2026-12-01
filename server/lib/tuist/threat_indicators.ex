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
  Invalid entries are skipped with a diagnostic; valid entries keep matching.
  Validation is cached per configuration snapshot and repeated on changes.
  """

  require Logger

  @fields [:user_agent, :path, :address, :name, :email]
  @rules_cache {__MODULE__, :validated_rules}

  @doc "Indicator kinds for one HTTP request; empty when nothing matches."
  def request_indicators(user_agent, path, address) do
    rules = rules()

    Enum.flat_map([user_agent: user_agent, path: path, address: address], fn {field, value} ->
      indicators(rules, field, value)
    end)
  end

  @doc "Indicator kind for an account, organization or project name, or nil."
  def name_indicator(name) do
    rules() |> indicators(:name, name) |> List.first()
  end

  @doc "Indicator kind for a sign-up email, or nil."
  def email_indicator(email) do
    rules() |> indicators(:email, email) |> List.first()
  end

  # Disposable, node-local cache of derived configuration, not shared state.
  # Match against one snapshot and revalidate when the runtime value changes.
  # This also avoids recompiling regexes or warning on every request.
  defp rules do
    configured = Tuist.Environment.threat_indicator_rules()

    case :persistent_term.get(@rules_cache, nil) do
      {^configured, validated} ->
        validated

      _ ->
        {validated, rejected} = validate_fields(configured)

        if rejected > 0 do
          Logger.warning("invalid threat indicator configuration ignored (#{rejected} entries)")
        end

        :persistent_term.put(@rules_cache, {configured, validated})
        validated
    end
  end

  # length/1 in these guards rejects improper lists, not empty lists.
  # credo:disable-for-next-line Credo.Check.Warning.ExpensiveEmptyEnumCheck
  defp validate_fields(fields) when is_list(fields) and length(fields) >= 0 do
    Enum.reduce(fields, {[], 0}, fn
      # credo:disable-for-next-line Credo.Check.Warning.ExpensiveEmptyEnumCheck
      {field, entries}, {valid, rejected} when field in @fields and is_list(entries) and length(entries) >= 0 ->
        if Keyword.has_key?(valid, field) do
          {valid, rejected + 1}
        else
          {rules, invalid} = validate_entries(entries)
          {Keyword.put(valid, field, rules), rejected + invalid}
        end

      _, {valid, rejected} ->
        {valid, rejected + 1}
    end)
  end

  defp validate_fields(_fields), do: {[], 1}

  defp validate_entries(entries) do
    {valid, rejected} =
      Enum.reduce(entries, {[], 0}, fn entry, {valid, rejected} ->
        case validate_entry(entry) do
          {:ok, rule} -> {[rule | valid], rejected}
          :error -> {valid, rejected + 1}
        end
      end)

    {Enum.reverse(valid), rejected}
  end

  defp validate_entry({label, matcher}) when is_binary(label) and byte_size(label) in 1..64 do
    with true <- Regex.match?(~r/\A[a-z_]+\z/, label),
         {:ok, matcher} <- validate_matcher(matcher) do
      {:ok, {label, matcher}}
    else
      _ -> :error
    end
  end

  defp validate_entry(_entry), do: :error

  # Rebuild from source/options instead of trusting a manually built or stale
  # Regex struct's re_pattern. Invalid syntax/options never reach matching.
  defp validate_matcher(%Regex{source: source, opts: opts})
       when is_binary(source) and (is_binary(opts) or is_list(opts)) do
    case Regex.compile(source, opts) do
      {:ok, regex} -> {:ok, regex}
      {:error, _reason} -> :error
    end
  rescue
    _error in [ArgumentError, FunctionClauseError] -> :error
  end

  # credo:disable-for-next-line Credo.Check.Warning.ExpensiveEmptyEnumCheck
  defp validate_matcher(values) when is_list(values) and length(values) >= 0 do
    if Enum.all?(values, &(is_binary(&1) and String.valid?(&1) and String.downcase(&1) == &1)) do
      {:ok, values}
    else
      :error
    end
  end

  defp validate_matcher(_matcher), do: :error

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
