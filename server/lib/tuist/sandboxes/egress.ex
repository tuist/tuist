defmodule Tuist.Sandboxes.Egress do
  @moduledoc """
  A Linux sandbox's egress policy: what its guest may reach over the network.
  It is stored on the sandbox (`egress`) as `%{"cidrs" => [...], "domains" =>
  [...], "mode" => "enforce" | "observe"}`, nil for open. Both lists empty is
  no internet. A domain is an exact name or `*.` and a suffix, matching the
  suffix and its subdomains. `observe` lets everything through and logs what
  `enforce` (the default, and what a stored policy without `mode` means) would
  have refused (`Tuist.Sandboxes.EgressLog`). The node enforces it
  (`infra/sandboxd/AGENTS.md`, "Egress"); only nodes that say `egress` in
  their hello take a sandbox with one, and only those that say
  `egress_changes` take an observe policy or a change
  (`Tuist.Sandboxes.update_egress/3`).

  Whatever the policy, the guest reaches the Tuist URL and the cache endpoint
  its commands get (`Tuist.Sandboxes.tuist_env/2`), so `tuist` and the cache
  keep working: `node_policy/3` adds their hosts to what the node receives.
  Port URLs and SSH reach the guest through the node, never its network, so a
  policy leaves them alone. An agent's sandbox also reaches the hosts that
  agent needs (`agent_hosts/2`, stored on the sandbox), and only that
  agent's: a Claude session reaches Anthropic, a Devin one doesn't. They are
  kept apart from the policy, so changing the policy never cuts the agent
  off. A sandbox created from a snapshot takes the
  snapshot's, which took its source's. An account's named policies
  (`Tuist.Sandboxes.EgressPolicies`) hold rules in this shape that sandboxes
  copy, and one of them can be the default for its new sandboxes.
  """

  alias Tuist.Environment

  # sandboxd's `egress.MaxEntries` is 512; the Tuist and agent hosts fit in
  # the rest.
  @max_entries 500
  @label ~r/\A[a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9_])?\z/
  @modes ~w(enforce observe)

  def max_entries, do: @max_entries

  @doc """
  Validates and normalizes a policy from a create or change: a map with
  `cidrs`, `domains` and `mode`, each optional. nil is open.
  """
  def normalize(nil), do: {:ok, nil}

  def normalize(%{} = egress) do
    cidrs = Map.get(egress, "cidrs", Map.get(egress, :cidrs, []))
    domains = Map.get(egress, "domains", Map.get(egress, :domains, []))
    mode = Map.get(egress, "mode", Map.get(egress, :mode)) || "enforce"
    extra = egress |> Map.keys() |> Enum.map(&to_string/1) |> Kernel.--(["cidrs", "domains", "mode"])

    cond do
      extra != [] ->
        {:error, "takes only `cidrs`, `domains` and `mode`"}

      mode not in @modes ->
        {:error, "`mode` must be `enforce` or `observe`"}

      not (is_list(cidrs) and is_list(domains)) ->
        {:error, "`cidrs` and `domains` must be lists of strings"}

      length(cidrs) + length(domains) > @max_entries ->
        {:error, "holds at most #{@max_entries} CIDRs and domains together"}

      true ->
        with {:ok, cidrs} <- map_all(cidrs, &cidr/1),
             {:ok, domains} <- map_all(domains, &domain/1) do
          {:ok, %{"cidrs" => Enum.uniq(cidrs), "domains" => Enum.uniq(domains), "mode" => mode}}
        end
    end
  end

  def normalize(_egress), do: {:error, "must be an object with `cidrs`, `domains` and `mode`"}

  @doc """
  A policy from the dashboard's form: `text` holds its destinations, one or
  more per line, separated by whitespace or commas; IPv4 addresses and CIDRs
  go to `cidrs`, the rest to `domains`. No destinations is no internet.
  """
  def from_entries(text, mode) when is_binary(text) do
    {cidrs, domains} =
      text
      |> String.split(~r/[\s,]+/, trim: true)
      |> Enum.split_with(&Regex.match?(~r/\A[0-9.]+(\/[0-9]+)?\z/, &1))

    normalize(%{"cidrs" => cidrs, "domains" => domains, "mode" => mode})
  end

  @doc "The destinations of `egress`, one per line, for the dashboard's form."
  def entries(nil), do: ""
  def entries(%{} = egress), do: Enum.join(Map.get(egress, "domains", []) ++ Map.get(egress, "cidrs", []), "\n")

  @doc "Whether `egress` only observes. A policy stored without `mode` enforces."
  def observe?(%{"mode" => "observe"}), do: true
  def observe?(_egress), do: false

  defp map_all(values, fun) do
    values
    |> Enum.reduce_while({:ok, []}, fn value, {:ok, acc} ->
      case fun.(value) do
        {:ok, normalized} -> {:cont, {:ok, [normalized | acc]}}
        {:error, _message} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, list} -> {:ok, Enum.reverse(list)}
      error -> error
    end
  end

  defp cidr(value) when is_binary(value) do
    {address, bits} =
      case String.split(String.trim(value), "/", parts: 2) do
        [address] -> {address, "32"}
        [address, bits] -> {address, bits}
      end

    with {:ok, {_, _, _, _} = ip} <- :inet.parse_strict_address(String.to_charlist(address)),
         {bits, ""} when bits in 0..32 <- Integer.parse(bits) do
      {:ok, "#{:inet.ntoa(mask(ip, bits))}/#{bits}"}
    else
      _ -> {:error, "`#{value}` in `cidrs` is not an IPv4 address or CIDR"}
    end
  end

  defp cidr(value), do: {:error, "`#{inspect(value)}` in `cidrs` is not a string"}

  defp mask({a, b, c, d}, bits) do
    <<n::32>> = <<a, b, c, d>>
    masked = Bitwise.band(n, 0xFFFFFFFF |> Bitwise.bsl(32 - bits) |> Bitwise.band(0xFFFFFFFF))
    <<a, b, c, d>> = <<masked::32>>
    {a, b, c, d}
  end

  defp domain(value) when is_binary(value) do
    normalized = value |> String.trim() |> String.downcase() |> String.trim_trailing(".")

    {prefix, name} =
      if String.starts_with?(normalized, "*."),
        do: {"*.", binary_part(normalized, 2, byte_size(normalized) - 2)},
        else: {"", normalized}

    if byte_size(name) in 1..253 and name |> String.split(".") |> Enum.all?(&Regex.match?(@label, &1)) do
      {:ok, prefix <> name}
    else
      {:error, "`#{value}` in `domains` is not a domain or `*.` and a domain"}
    end
  end

  defp domain(value), do: {:error, "`#{inspect(value)}` in `domains` is not a string"}

  @doc """
  The hosts an agent's sandbox needs to work, by the kind of agent.

  `repository_url` is the repository Tuist clones into a Managed Agents
  sandbox. Claude Code needs no Git host: its runner's Git traffic goes
  through `api.anthropic.com` (`--use-anthropic-git-proxy`). Devin's worker
  comes from `static.devin.ai` and connects to the gateway its claim names.
  An Orb's Amp client connects to Amp's URL and to `tunnel.ampcode.com`, and
  installs from `static.ampcode.com`. Its spawn doesn't say which repository
  Amp clones, so every Orb reaches `github.com`.
  """
  def agent_hosts(kind, url \\ nil)

  def agent_hosts(:managed_agents, repository_url),
    do: hosts([Environment.anthropic_api_url()]) ++ Enum.filter(hosts([repository_url]), &(&1 == "github.com"))

  def agent_hosts(:claude_code, _url), do: ["api.anthropic.com"]
  def agent_hosts(:gemini_managed_agents, _url), do: hosts([Environment.gemini_api_url()])
  def agent_hosts(:devin, gateway_url), do: Enum.uniq(["*.devin.ai" | hosts([gateway_url])])

  def agent_hosts(:amp, amp_url), do: hosts([amp_url]) ++ ["tunnel.ampcode.com", "static.ampcode.com", "github.com"]

  defp hosts(urls) do
    urls
    |> Enum.filter(&is_binary/1)
    |> Enum.map(&URI.parse(&1).host)
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.map(&String.downcase/1)
  end

  @doc """
  What the node enforces for `egress`: the policy plus the hosts of `urls`,
  the Tuist URL and cache endpoint the sandbox's commands get, and the
  sandbox's `agent_hosts`. nil stays nil.
  """
  def node_policy(egress, urls, agent_hosts \\ [])

  def node_policy(nil, _urls, _agent_hosts), do: nil

  def node_policy(%{} = egress, urls, agent_hosts) do
    {ips, names} =
      Enum.split_with(
        hosts(urls) ++ agent_hosts,
        &match?({:ok, {_, _, _, _}}, :inet.parse_strict_address(String.to_charlist(&1)))
      )

    policy = %{
      cidrs: Enum.uniq(Map.get(egress, "cidrs", []) ++ Enum.map(ips, &(&1 <> "/32"))),
      domains: Enum.uniq(Map.get(egress, "domains", []) ++ names)
    }

    # Only an observe policy names its mode, so a node that predates modes
    # never receives one it would ignore (`Capacity` keeps them apart).
    if observe?(egress), do: Map.put(policy, :mode, "observe"), else: policy
  end
end
