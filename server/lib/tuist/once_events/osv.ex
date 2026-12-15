defmodule Tuist.OnceEvents.OSV do
  @moduledoc "Version lookups against the public OSV database."

  @database "https://api.osv.dev/v1/query"
  @max_body_bytes 2 * 1024 * 1024
  @max_pages 4

  def database, do: @database

  def lookup(%{"ecosystem" => ecosystem, "name" => name, "version" => version} = coordinate) do
    query = %{"package" => %{"ecosystem" => ecosystem, "name" => name}, "version" => version}
    lookup_pages(query, coordinate, %{}, true, @max_pages)
  end

  defp lookup_pages(_query, _coordinate, advisories, _valid?, 0), do: {:failed, advisories}

  defp lookup_pages(query, coordinate, advisories, valid?, remaining) do
    with {:ok, %Req.Response{status: 200, body: body}} <- request(query),
         {:ok, page} <- decode_page(body),
         {:ok, records, token} <- page_records(page) do
      {advisories, valid?} = Enum.reduce(records, {advisories, valid?}, &collect(&1, &2, coordinate))

      case token do
        token when token in [nil, ""] ->
          {if(valid?, do: :ok, else: :failed), advisories}

        token when is_binary(token) and byte_size(token) <= 4_096 ->
          lookup_pages(Map.put(query, "page_token", token), coordinate, advisories, valid?, remaining - 1)

        _ ->
          {:failed, advisories}
      end
    else
      _ -> {:failed, advisories}
    end
  end

  defp request(query) do
    Req.post(@database,
      json: query,
      headers: [{"accept-encoding", "identity"}],
      redirect: false,
      retry: false,
      receive_timeout: 5_000,
      pool_timeout: 2_000,
      connect_options: [timeout: 3_000],
      decode_body: false,
      into: &collect_body/2
    )
  end

  defp collect_body({:data, chunk}, {req, response}) do
    {previous, bytes} = if response.body == "", do: {[], 0}, else: response.body
    bytes = bytes + byte_size(chunk)

    if bytes <= @max_body_bytes do
      {:cont, {req, %{response | body: {[chunk | previous], bytes}}}}
    else
      {:halt, {req, %{response | body: :too_large}}}
    end
  end

  defp decode_page({chunks, _bytes}), do: chunks |> Enum.reverse() |> IO.iodata_to_binary() |> JSON.decode()
  defp decode_page(_body), do: :error

  defp page_records(%{"vulns" => records} = page) when is_list(records), do: {:ok, records, page["next_page_token"]}
  defp page_records(page) when is_map(page) and map_size(page) == 0, do: {:ok, [], nil}
  defp page_records(_page), do: :error

  defp collect(%{"id" => id} = record, {advisories, valid?}, coordinate) when is_binary(id) do
    cond do
      not Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9._-]{0,127}\z/, id) ->
        {advisories, false}

      is_binary(record["withdrawn"]) and record["withdrawn"] != "" ->
        {advisories, valid?}

      map_size(advisories) >= 100 and not Map.has_key?(advisories, id) ->
        {advisories, false}

      true ->
        advisory = %{
          "id" => id,
          "summary" => summary(record["summary"]),
          "fixed_versions" => fixed_versions(record["affected"], coordinate)
        }

        {Map.put(advisories, id, advisory), valid?}
    end
  end

  defp collect(_record, {advisories, _valid?}, _coordinate), do: {advisories, false}

  defp summary(value) when is_binary(value), do: value |> String.replace(<<0>>, "") |> String.byte_slice(0, 500)
  defp summary(_value), do: nil

  defp fixed_versions(affected, coordinate) when is_list(affected) do
    for_result =
      for %{"package" => %{"ecosystem" => ecosystem, "name" => name}, "ranges" => ranges} <- affected,
          ecosystem == coordinate["ecosystem"],
          name == coordinate["name"],
          is_list(ranges),
          %{"type" => type, "events" => events} <- ranges,
          type in ["SEMVER", "ECOSYSTEM"],
          is_list(events),
          %{"fixed" => version} <- events,
          is_binary(version),
          byte_size(version) in 1..256,
          not Regex.match?(~r/\p{Cc}/u, version),
          uniq: true do
        version
      end

    Enum.take(for_result, 20)
  end

  defp fixed_versions(_affected, _coordinate), do: []
end
