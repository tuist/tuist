defmodule LuftServer.Plugins.App do
  @moduledoc """
  A plugin's contract: the collections it stores and the actions it offers.
  Agents write it, so every key is checked and anything unknown is refused.

  Authors list collections, fields and actions in the order people see them.
  Everything else uses the checked form, which keys them by name and keeps that
  order in `position`.

  Shipped plugins depend on every type and limit here. Add types and raise
  limits, but never remove or lower one; `priv/plugins/surface.json` records them
  and a test fails when an entry goes missing.
  """

  @types ~w(string text integer number boolean date enum reference)
  @limits %{
    "collections" => 20,
    "fields" => 40,
    "actions" => 40,
    "enum_values" => 50,
    "records_per_collection" => 1_000,
    "record_bytes" => 32_768,
    "string_bytes" => 1_000,
    "text_bytes" => 16_384
  }
  @name ~r/\A[a-z][a-z0-9_]{0,39}\z/
  @reserved ~w(id revision created_at updated_at)
  @safe_integer 9_007_199_254_740_991

  def types, do: @types
  def limits, do: @limits

  @doc "Turns an author's contract into its checked form, or says what to fix."
  def validate(app) do
    with :ok <- keys(app, "The app", ~w(collections actions)),
         {:ok, collections} <- named(app["collections"] || [], "collections", &collection/2),
         {:ok, actions} <- named(app["actions"] || [], "actions", &action/2),
         :ok <- references(collections, collections),
         :ok <- references(collections, actions) do
      {:ok, %{"collections" => collections, "actions" => actions}}
    end
  end

  @doc "The author's form of a checked contract."
  def author(app) do
    %{
      "collections" =>
        listed(app["collections"], &Map.update!(&1, "fields", fn f -> listed(f) end)),
      "actions" => listed(app["actions"], &Map.update!(&1, "input", fn f -> listed(f) end))
    }
  end

  defp listed(named, fun \\ & &1) do
    for {name, value} <- Enum.sort_by(named, fn {_, value} -> value["position"] end),
        do: value |> Map.delete("position") |> Map.put("name", name) |> fun.()
  end

  @doc """
  Checks `values` against `fields` and fills defaults. Every problem is one
  sentence the plugin's author or the person filling a form can act on.

  With `defaults: false` an optional field left out stays empty: a stored
  record's field is empty because someone cleared it.
  """
  def values(fields, values, opts \\ [])

  def values(fields, values, opts) when is_map(values) do
    fill? = Keyword.get(opts, :defaults, true)
    unknown = Map.keys(values) -- Map.keys(fields)

    if unknown == [] do
      Enum.reduce_while(fields, {:ok, %{}}, fn {name, field}, {:ok, all} ->
        case value(field, Map.get(values, name), fill?) do
          {:ok, nil} -> {:cont, {:ok, all}}
          {:ok, value} -> {:cont, {:ok, Map.put(all, name, value)}}
          {:error, problem} -> {:halt, {:error, "#{field["title"]} #{problem}"}}
        end
      end)
    else
      {:error, "There is no field called #{unknown |> hd() |> String.slice(0, 100)}."}
    end
  end

  def values(_fields, _values, _opts), do: {:error, "Give the values as named fields."}

  defp value(%{"required" => true} = field, nil, _fill?) do
    if Map.has_key?(field, "default"),
      do: {:ok, field["default"]},
      else: {:error, "is required."}
  end

  defp value(field, nil, fill?), do: {:ok, if(fill?, do: field["default"])}
  defp value(field, value, _fill?), do: typed(field, value)

  defp typed(%{"type" => type} = field, value)
       when type in ~w(string text) and is_binary(value) do
    cond do
      not String.valid?(value) -> {:error, "must be text."}
      byte_size(value) > @limits["#{type}_bytes"] -> {:error, "is too long."}
      field["required"] == true and String.trim(value) == "" -> {:error, "is required."}
      true -> {:ok, value}
    end
  end

  # Lua has one number type for both, so a whole float is an integer here.
  defp typed(%{"type" => "integer"}, value) when is_float(value) and trunc(value) == value,
    do: typed(%{"type" => "integer"}, trunc(value))

  defp typed(%{"type" => type}, value)
       when type in ~w(integer number) and is_integer(value) and abs(value) <= @safe_integer,
       do: {:ok, value}

  defp typed(%{"type" => "number"}, value) when is_float(value), do: {:ok, value}
  defp typed(%{"type" => "boolean"}, value) when is_boolean(value), do: {:ok, value}

  defp typed(%{"type" => "date"}, value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, _} -> {:ok, value}
      _ -> {:error, "must be a date such as 2026-01-31."}
    end
  end

  defp typed(%{"type" => "enum", "values" => values}, value) do
    if value in values,
      do: {:ok, value},
      else: {:error, "must be one of #{Enum.join(values, ", ")}."}
  end

  defp typed(%{"type" => "reference"}, value) do
    case Ecto.UUID.cast(value) do
      {:ok, ^value} -> {:ok, value}
      _ -> {:error, "must be the id of a record."}
    end
  end

  defp typed(%{"type" => type}, _value), do: {:error, "must be a #{type}."}

  defp collection(value, at) do
    with :ok <- keys(value, at, ~w(title fields)),
         :ok <- title(value["title"], at),
         {:ok, fields} <- named(value["fields"], "fields", &field(&1, &2, true)),
         :ok <- check(fields != %{}, "#{at} needs at least one field.") do
      {:ok, %{"title" => value["title"], "fields" => fields}}
    end
  end

  defp action(value, at) do
    with :ok <- keys(value, at, ~w(title record input destructive)),
         :ok <- title(value["title"], at),
         :ok <-
           check(
             value["destructive"] in [nil, true, false],
             "#{at}: destructive is true or false."
           ),
         :ok <-
           check(
             is_nil(value["record"]) or is_binary(value["record"]),
             "#{at}: record names a collection."
           ),
         {:ok, input} <- named(value["input"] || [], "fields", &field(&1, &2, false)) do
      {:ok, value |> Map.take(~w(title record destructive)) |> Map.put("input", input)}
    end
  end

  defp field(value, at, stored?) do
    allowed =
      ~w(title type required default values collection) ++ if(stored?, do: ["was"], else: [])

    with :ok <- keys(value, at, allowed),
         :ok <- title(value["title"], at),
         :ok <-
           check(value["type"] in @types, "#{at}: type is one of #{Enum.join(@types, ", ")}."),
         :ok <-
           check(value["required"] in [nil, true, false], "#{at}: required is true or false."),
         :ok <-
           check(
             is_nil(value["was"]) or is_binary(value["was"]),
             "#{at}: was names the old field."
           ),
         :ok <- choices(value, at),
         {:ok, default} <- default(value, at) do
      {:ok, Map.merge(value, default)}
    end
  end

  defp choices(%{"type" => "enum", "values" => values}, at) when is_list(values) do
    check(
      length(values) in 1..@limits["enum_values"] and Enum.uniq(values) == values and
        Enum.all?(values, &(is_binary(&1) and String.valid?(&1) and byte_size(&1) in 1..100)),
      "#{at}: give 1 to #{@limits["enum_values"]} different short values."
    )
  end

  defp choices(%{"type" => "enum"}, at), do: {:error, "#{at}: an enum needs values."}

  defp choices(%{"type" => "reference"} = field, at),
    do: check(is_binary(field["collection"]), "#{at}: a reference needs a collection.")

  defp choices(field, at),
    do:
      check(
        not Map.has_key?(field, "values") and not Map.has_key?(field, "collection"),
        "#{at}: values and collection don't apply to #{field["type"]}."
      )

  defp default(%{"default" => nil}, at), do: {:error, "#{at}: leave default out instead of null."}

  defp default(%{"default" => value} = field, at) do
    case typed(field, value) do
      {:ok, value} -> {:ok, %{"default" => value}}
      {:error, problem} -> {:error, "#{at}: default #{problem}"}
    end
  end

  defp default(_field, _at), do: {:ok, %{}}

  # Collections check their fields' references; actions also name a collection.
  defp references(collections, owners) do
    Enum.find_value(owners, :ok, fn {owner, value} ->
      targets =
        for {_, %{"collection" => target}} <- value["fields"] || value["input"], do: target

      missing =
        Enum.reject([value["record"] | targets], &(is_nil(&1) or is_map_key(collections, &1)))

      if missing != [],
        do: {:error, "#{owner} refers to a collection that isn't there: #{hd(missing)}."}
    end)
  end

  defp named(values, kind, fun) when is_list(values) do
    if length(values) > @limits[kind] do
      {:error, "There can be at most #{@limits[kind]} #{kind}."}
    else
      values
      |> Enum.with_index()
      |> Enum.reduce_while({:ok, %{}}, fn {value, position}, {:ok, all} ->
        with {:ok, name, value} <- take_name(value, kind),
             :ok <- check(not is_map_key(all, name), "#{kind} has #{name} twice."),
             {:ok, value} <- fun.(value, name) do
          {:cont, {:ok, Map.put(all, name, Map.put(value, "position", position))}}
        else
          error -> {:halt, error}
        end
      end)
    end
  end

  defp named(_values, kind, _fun), do: {:error, "Give #{kind} as a list."}

  defp take_name(%{"name" => name} = value, kind) when is_binary(name) do
    with :ok <- name(name, kind), do: {:ok, name, Map.delete(value, "name")}
  end

  defp take_name(_value, kind), do: {:error, "Everything in #{kind} needs a name."}

  defp name(name, kind) do
    check(
      Regex.match?(@name, name) and not (kind == "fields" and name in @reserved),
      "#{name} can't be a name in #{kind}: use lowercase letters, digits and underscores, and not #{Enum.join(@reserved, ", ")}."
    )
  end

  defp title(title, at) do
    check(
      is_binary(title) and String.valid?(title) and String.trim(title) != "" and
        String.length(title) <= 60 and not (title =~ ~r/[\p{C}\p{Zl}\p{Zp}]/u),
      "#{at} needs a title of 1 to 60 characters on one line."
    )
  end

  defp keys(value, at, allowed) when is_map(value) do
    unknown = Map.keys(value) -- allowed
    check(unknown == [], "#{at} has keys Luft doesn't know: #{Enum.join(unknown, ", ")}.")
  end

  defp keys(_value, at, _allowed), do: {:error, "#{at} must be an object."}

  defp check(true, _message), do: :ok
  defp check(false, message), do: {:error, message}
end
