defmodule Tuist.Authentication.SignupDomains do
  @moduledoc """
  Hosted registration policy. Keep reviewed exceptions separate from the
  daily snapshots. Only programmatic inbox providers block subdomains.
  """

  @local_disposable ~w(shitpost.email)
  @personal_relay_suffixes ~w(.mozmail.com .anonaddy.com .anonaddy.me .addy.io .simplelogin.com .simplelogin.co)
  @privacy_relays MapSet.new(~w(
    privaterelay.appleid.com duck.com mozmail.com relay.firefox.com addy.io anonaddy.com anonaddy.me
    simplelogin.co simplelogin.com simplelogin.fr simplelogin.io slmail.me slmails.com aleeas.com
    8alias.com 8shield.net dralias.com pass2mail.com passfwd.com passinbox.com passmail.com passmail.net silomails.com
  ))
  @programmatic_providers ~w(agentmail.to)

  def load! do
    path = Application.app_dir(:tuist, "priv/signup")
    services = path |> Path.join("mailservices.json") |> File.read!() |> JSON.decode!()

    # Mailcat offers automated inboxes without registration but isn't in the snapshot.
    programmatic =
      for provider <- @programmatic_providers,
          host <- Map.fetch!(Map.fetch!(services, provider), "hosts"),
          into: MapSet.new(["mailcat.ai"]),
          do: host

    disposable = path |> Path.join("domains.txt") |> File.read!() |> parse_domains!()
    :persistent_term.put(__MODULE__, {disposable, programmatic})
  end

  @doc false
  def parse_domains!(contents) do
    domains = contents |> String.split(["\r\n", "\n"], trim: true) |> MapSet.new()

    if not MapSet.member?(domains, "mailinator.com") or MapSet.member?(domains, "gmail.com") do
      raise ArgumentError, "Invalid disposable domain snapshot"
    end

    domains
    |> MapSet.difference(@privacy_relays)
    |> MapSet.reject(&String.ends_with?(&1, @personal_relay_suffixes))
  end

  def verify_signup(email) do
    if Tuist.FeatureFlags.signup_domain_filter_enabled?(), do: verify(email), else: :ok
  end

  def verify(email, policy \\ :persistent_term.get(__MODULE__))

  def verify(email, policy) when is_binary(email) do
    case String.split(String.trim(email), "@", parts: 2) do
      [_, domain] when byte_size(domain) > 253 ->
        {:error, :unsupported_email}

      [_, domain] ->
        domain |> String.downcase() |> check(policy)

      _ ->
        :ok
    end
  end

  def verify(_, _), do: :ok

  defp check(domain, {disposable, programmatic}) do
    cond do
      domain in Tuist.Environment.signup_domain_allowlist() ->
        :ok

      Enum.any?(programmatic, &(domain == &1 or String.ends_with?(domain, "." <> &1))) ->
        reject(:programmatic)

      domain in @local_disposable or MapSet.member?(disposable, domain) ->
        reject(:disposable)

      true ->
        :ok
    end
  end

  defp reject(reason) do
    :telemetry.execute([:tuist, :authentication, :signup_domain_rejected], %{count: 1}, %{reason: reason})
    {:error, :unsupported_email}
  end
end
