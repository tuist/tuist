defmodule Tuist.Authentication.SignupDomains do
  @moduledoc """
  Hosted registration policy. Only reviewed programmatic inbox providers
  supplement the standard disposable list. Lack of identity checks alone
  would also exclude ordinary Outlook and privacy email accounts.
  """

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
  end

  def verify(email) when is_binary(email) do
    case String.split(String.trim(email), "@", parts: 2) do
      [_, domain] when byte_size(domain) > 253 ->
        {:error, :unsupported_email}

      [_, domain] ->
        domain |> String.downcase() |> check(:persistent_term.get(__MODULE__))

      _ ->
        :ok
    end
  end

  def verify(_), do: :ok

  defp check(domain, {disposable, programmatic}) do
    cond do
      domain in Tuist.Environment.signup_domain_allowlist() ->
        :ok

      Enum.any?(programmatic, &(domain == &1 or String.ends_with?(domain, "." <> &1))) ->
        reject(:programmatic)

      MapSet.member?(disposable, domain) ->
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
