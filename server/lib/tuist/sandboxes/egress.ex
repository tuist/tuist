defmodule Tuist.Sandboxes.Egress do
  @moduledoc """
  A Linux sandbox's egress policy: what its guest may reach over the network.
  It is stored on the sandbox (`egress`) as `%{"cidrs" => [...], "domains" =>
  [...]}`, nil for open. Both lists empty is no internet. A domain is an exact
  name or `*.` and a suffix, matching the suffix and its subdomains. The node
  enforces it (`infra/sandboxd/AGENTS.md`, "Egress"); only nodes that say
  `egress` in their hello take a sandbox with one.

  Whatever the policy, the guest reaches the Tuist URL and the cache endpoint
  its commands get (`Tuist.Sandboxes.tuist_env/2`), so `tuist` and the cache
  keep working: `node_policy/3` adds their hosts to what the node receives.
  Port URLs and SSH reach the guest through the node, never its network, so a
  policy leaves them alone. A sandbox's policy can't be changed after create
  yet, and a
  sandbox created from a snapshot takes the snapshot's, which took its
  source's.
  """

  # sandboxd's `egress.MaxEntries` is 512; the Tuist hosts fit in the rest.
  @max_entries 500
  @label ~r/\A[a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9_])?\z/

  def max_entries, do: @max_entries

  @doc """
  Validates and normalizes a policy from a create: a map with `cidrs` and
  `domains`, either optional. nil is open.
  """
  def normalize(nil), do: {:ok, nil}

  def normalize(%{} = egress) do
    cidrs = Map.get(egress, "cidrs", Map.get(egress, :cidrs, []))
    domains = Map.get(egress, "domains", Map.get(egress, :domains, []))
    extra = egress |> Map.keys() |> Enum.map(&to_string/1) |> Kernel.--(["cidrs", "domains"])

    cond do
      extra != [] ->
        {:error, "takes only `cidrs` and `domains`"}

      not (is_list(cidrs) and is_list(domains)) ->
        {:error, "`cidrs` and `domains` must be lists of strings"}

      length(cidrs) + length(domains) > @max_entries ->
        {:error, "holds at most #{@max_entries} CIDRs and domains together"}

      true ->
        with {:ok, cidrs} <- map_all(cidrs, &cidr/1),
             {:ok, domains} <- map_all(domains, &domain/1) do
          {:ok, %{"cidrs" => Enum.uniq(cidrs), "domains" => Enum.uniq(domains)}}
        end
    end
  end

  def normalize(_egress), do: {:error, "must be an object with `cidrs` and `domains`"}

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
  What the node enforces for `egress`: the policy plus the hosts of `urls`,
  the Tuist URL and cache endpoint the sandbox's commands get. nil stays nil.
  """
  def node_policy(nil, _urls), do: nil

  def node_policy(%{} = egress, urls) do
    {ips, names} =
      urls
      |> Enum.filter(&is_binary/1)
      |> Enum.map(&URI.parse(&1).host)
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.split_with(&match?({:ok, {_, _, _, _}}, :inet.parse_strict_address(String.to_charlist(&1))))

    %{
      cidrs: Enum.uniq(Map.get(egress, "cidrs", []) ++ Enum.map(ips, &(&1 <> "/32"))),
      domains: Enum.uniq(Map.get(egress, "domains", []) ++ Enum.map(names, &String.downcase/1))
    }
  end
end
