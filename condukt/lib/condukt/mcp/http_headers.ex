defmodule Condukt.MCP.HttpHeaders do
  @moduledoc false

  @token ~r/^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$/
  @data_keywords ~w(const default enum examples)
  @indirect ~w($ref $dynamicRef allOf anyOf oneOf if then else)
  @max_safe_integer 9_007_199_254_740_991

  # Schemas and annotations are untrusted server input. A bounded walk also
  # rejects annotations hidden in composition/$ref branches instead of sending
  # a tool call with missing routing headers.
  def bindings(schema) when is_map(schema) do
    case walk([{schema, [], 0}], [], MapSet.new(), 0) do
      {:ok, bindings} -> {:ok, Enum.reverse(bindings)}
      :error -> {:error, :invalid_header_annotations}
    end
  end

  def bindings(_), do: {:error, :invalid_header_annotations}

  defp walk([], bindings, _seen, _count), do: {:ok, bindings}
  defp walk(_, _, _, count) when count > 10_000, do: :error
  defp walk([{_, _, depth} | _], _, _, _) when depth > 64, do: :error

  defp walk([{schema, path, depth} | rest], bindings, seen, count) when is_map(schema) do
    properties = Map.get(schema, "properties", %{})

    with true <- map_size(schema) + count <= 10_000,
         true <- not is_map(properties) or map_size(properties) + count <= 10_000,
         {:ok, bindings, seen} <- annotation(schema, path, bindings, seen) do
      children = Enum.flat_map(schema, &child_schemas(&1, path, depth))
      walk(children ++ rest, bindings, seen, count + 1)
    else
      _ -> :error
    end
  end

  defp walk([{items, _, depth} | rest], bindings, seen, count) when is_list(items) do
    if length(items) + count > 10_000 do
      :error
    else
      walk(Enum.map(items, &{&1, nil, depth + 1}) ++ rest, bindings, seen, count + length(items))
    end
  end

  defp walk([_ | rest], bindings, seen, count), do: walk(rest, bindings, seen, count + 1)

  defp child_schemas({"properties", properties}, path, depth) when is_map(properties) do
    Enum.map(properties, fn {key, value} -> {value, if(path, do: path ++ [key]), depth + 1} end)
  end

  defp child_schemas({key, _}, _, _) when key in @data_keywords or key == "x-mcp-header", do: []
  defp child_schemas({_, value}, _, depth), do: [{value, nil, depth + 1}]

  defp annotation(%{"x-mcp-header" => header} = schema, path, bindings, seen) do
    types = schema |> Map.get("type") |> List.wrap() |> Enum.reject(&(&1 == "null"))

    if is_list(path) and path != [] and valid_header_name?(header) and
         not MapSet.member?(seen, String.downcase(header)) and
         types in [["string"], ["integer"], ["boolean"]] and length(bindings) < 64 and
         not Enum.any?(@indirect, &Map.has_key?(schema, &1)) do
      {:ok, [{path, header, hd(types)} | bindings], MapSet.put(seen, String.downcase(header))}
    else
      :error
    end
  end

  defp annotation(_, _, bindings, seen), do: {:ok, bindings, seen}

  defp valid_header_name?(header) when is_binary(header) and byte_size(header) in 1..128,
    do: Regex.match?(@token, header)

  defp valid_header_name?(_), do: false

  def tool_headers(bindings, args) do
    Enum.reduce_while(bindings, {:ok, []}, fn {path, header, type}, {:ok, headers} ->
      case value(get_in_path(args, path), type) do
        :omit -> {:cont, {:ok, headers}}
        {:ok, value} -> {:cont, {:ok, [{"mcp-param-" <> header, encode(value)} | headers]}}
        :error -> {:halt, {:error, :invalid_header_argument}}
      end
    end)
    |> case do
      {:ok, headers} -> bounded(headers)
      error -> error
    end
  end

  defp get_in_path(value, []), do: value
  defp get_in_path(map, [key | rest]) when is_map(map), do: get_in_path(Map.get(map, key), rest)
  defp get_in_path(_, _), do: nil

  defp value(nil, _), do: :omit
  defp value(value, "string") when is_binary(value) and byte_size(value) <= 12_000, do: {:ok, value}
  defp value(value, "boolean") when is_boolean(value), do: {:ok, to_string(value)}
  defp value(value, "integer") when is_integer(value) and abs(value) <= @max_safe_integer, do: {:ok, to_string(value)}
  defp value(_, _), do: :error

  def standard(method, params) do
    headers = [{"mcp-method", method}, {"mcp-protocol-version", "2026-07-28"}]

    case {method, params} do
      {"tools/call", %{"name" => name}} when is_binary(name) and byte_size(name) <= 12_000 ->
        {:ok, [{"mcp-name", encode(name)} | headers]}

      {"tools/call", _} ->
        {:error, :invalid_tool_name}

      _ ->
        {:ok, headers}
    end
  end

  def bounded(headers) do
    if Enum.reduce(headers, 0, fn {key, value}, bytes -> bytes + byte_size(key) + byte_size(value) end) <= 16_384,
      do: {:ok, headers},
      else: {:error, :request_headers_too_large}
  end

  def encode(value) do
    if String.valid?(value) and String.trim(value) == value and
         not (String.starts_with?(value, "=?base64?") and String.ends_with?(value, "?=")) and
         Enum.all?(:binary.bin_to_list(value), &(&1 in 32..126)) do
      value
    else
      "=?base64?" <> Base.encode64(value) <> "?="
    end
  end
end
