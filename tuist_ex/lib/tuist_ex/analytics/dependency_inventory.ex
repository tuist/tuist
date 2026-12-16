defmodule TuistEx.Analytics.DependencyInventory do
  @moduledoc false

  alias TuistEx.HTTP

  @timeouts [timeout: 2_000, connect_timeout: 1_000]
  @max_bytes 1_048_576

  def publish(project_url, token, report) do
    url = project_url <> "/dependencies"
    headers = [{"authorization", "Bearer " <> token}]
    id = report[:id] || report["id"]
    scope = "mix:#{Mix.env()}:#{Mix.target()}"

    with true <- identifier?(id),
         true <- byte_size(scope) <= 512 and Regex.match?(~r/\Amix:[\w.-]+:[\w.-]+\z/, scope),
         {:ok, 200, %{"version" => 1}} <-
           HTTP.request(:get, url <> "/capabilities", nil, headers, @timeouts) do
      body = snapshot(Mix.Dep.cached(), scope)
      HTTP.request(:put, url <> "/mix/" <> id, body, headers, @timeouts)
    end
  catch
    _, _ -> :ok
  end

  def snapshot(deps, scope) do
    body = %{version: 1, scope: scope, dependencies: []}
    remaining = @max_bytes - byte_size(JSON.encode!(body))

    {rows, _} =
      deps
      |> Stream.map(&dependency/1)
      |> Stream.reject(&is_nil/1)
      |> Stream.uniq()
      |> Stream.take(5000)
      |> Enum.reduce_while({[], remaining}, fn row, {rows, left} = acc ->
        bytes = byte_size(JSON.encode!(row)) + if(rows == [], do: 0, else: 1)

        if bytes <= left,
          do: {:cont, {[row | rows], left - bytes}},
          else: {:halt, acc}
      end)

    %{body | dependencies: Enum.reverse(rows)}
  end

  # Match the active SCM as well as the lock: a path override can leave an old lock behind.
  defp dependency(%Mix.Dep{scm: scm, app: app, opts: opts}) do
    case {scm, opts[:lock]} do
      {Hex.SCM, lock} when tuple_size(lock) >= 3 and elem(lock, 0) == :hex ->
        name = to_string(elem(lock, 1))
        version = elem(lock, 2)
        repo = if tuple_size(lock) >= 7, do: elem(lock, 6), else: opts[:repo]
        namespace = if repo == "hexpm", do: "hex.public", else: "hex.other"

        if identifier?(name) and identifier?(version),
          do: %{namespace: namespace, name: name, version: version}

      {Mix.SCM.Git, {:git, _url, revision, _options}} ->
        name = Atom.to_string(app)

        if identifier?(name) and identifier?(revision) and
             Regex.match?(~r/\A[0-9a-fA-F]+\z/, revision),
           do: %{namespace: "git", name: name, version: "", revision: revision}

      _ ->
        nil
    end
  end

  defp identifier?(value) do
    is_binary(value) and byte_size(value) in 1..512 and
      Regex.match?(~r/\A[\w+-][\w.+-]*\z/, value)
  end
end
