defmodule Tuist.Tests.Coverage.ExcludedPaths do
  @moduledoc """
  The paths left out of every coverage figure: generated code, whose lines no
  test is expected to cover and which would otherwise dominate a pull request
  that regenerates it. The same defaults apply to every project for now:

  - `**/Derived/**`: what Tuist generates into a project's `Derived` directory
    (resource and bundle accessors);
  - `**/*.generated.swift`: SwiftGen's and Sourcery's conventional output;
  - `**/*.pb.swift`, `**/*.grpc.swift`: Swift Protobuf and gRPC stubs.

  Dependency checkouts never reach a figure (the parser leaves them out), and
  neither does test code (`is_test`).

  Globs match the whole repository-relative path, with Git's pathspec glob
  rules: `*` and `?` stay within a directory, `**/` matches any number of
  directories, and `/**` everything inside a directory.

  Excluded files are still stored with their line data, and left out of a
  run's totals, targets, files, patch coverage and gaps when those are read.
  """

  import Bitwise

  @globs ["**/Derived/**", "**/*.generated.swift", "**/*.pb.swift", "**/*.grpc.swift"]

  @doc "The globs every project's coverage leaves out."
  def globs, do: @globs

  @doc """
  One anchored regular expression matching any of the globs, valid for both
  ClickHouse's `match` (RE2) and Elixir's `Regex`, or nil when there are no
  globs.

  Elixir's `Regex` backtracks, so a pattern from globs a client sent takes
  time polynomial in a path's length with the number of `*` and `**` (and
  raises once it reaches PCRE's match limit): match client globs in Elixir
  with `matcher/1` instead.
  """
  def pattern([]), do: nil

  def pattern(globs) when is_list(globs) do
    "^(?:" <> Enum.map_join(globs, "|", &(&1 |> tokens() |> regex())) <> ")$"
  end

  @doc """
  A matcher for any of the globs that matches a path in time linear in its
  length, whatever the globs (`match?/2`), or nil when there are no globs. It
  matches exactly the paths `pattern/1`'s regular expression does.

  It simulates the globs' automaton over the path's bytes with one bit per
  glob position: `adv` is a byte matching a position, `loop` a `*` (or a
  trailing `**`) taking it, and `dirs` the positions of a `**/`, whose `.*/`
  `inside` tracks until a `/` ends it.
  """
  def matcher([]), do: nil

  def matcher(globs) when is_list(globs) do
    positions =
      Enum.flat_map(globs, &(&1 |> tokens() |> Enum.flat_map(fn token -> positions(token) end) |> Kernel.++([:accept])))

    all = (1 <<< length(positions)) - 1

    # The positions of each kind, and of each byte or class they match. A
    # glob starts after the one before it accepts.
    {start, accept, kinds} =
      positions
      |> Enum.with_index()
      |> Enum.reduce({1, 0, %{}}, fn
        {:accept, i}, {start, accept, kinds} -> {start ||| 1 <<< (i + 1), accept ||| 1 <<< i, kinds}
        {kind, i}, {start, accept, kinds} -> {start, accept, Map.update(kinds, kind, 1 <<< i, &(&1 ||| 1 <<< i))}
      end)

    one = Map.get(kinds, :one, 0)
    classes = for {{:class, class}, bits} <- kinds, do: {class_bytes(class), bits}

    bytes =
      List.to_tuple(
        for byte <- 0..255 do
          bits = Map.get(kinds, {:byte, byte}, 0) ||| if(byte == ?/, do: 0, else: one)

          Enum.reduce(classes, bits, fn {set, class}, bits ->
            if (set >>> byte &&& 1) == 1, do: bits ||| class, else: bits
          end)
        end
      )

    star = Map.get(kinds, :star, 0)
    rest = Map.get(kinds, :rest, 0)
    dirs = Map.get(kinds, :dirs, 0)

    %{
      bytes: bytes,
      star: star,
      rest: rest,
      dirs: dirs,
      skip: star ||| rest ||| dirs,
      start: start &&& all,
      accept: accept
    }
  end

  @doc "Whether a matcher from `matcher/1` matches `path`; nil matches nothing."
  def match?(nil, _path), do: false

  def match?(%{} = matcher, path) when is_binary(path) do
    current = closure(matcher, matcher.start)
    step(matcher, path, current, current &&& matcher.dirs)
  end

  defp step(matcher, "", current, _inside), do: (current &&& matcher.accept) != 0
  defp step(_matcher, _path, 0, 0), do: false

  defp step(matcher, <<byte, rest::binary>>, current, inside) do
    adv = (current &&& elem(matcher.bytes, byte)) <<< 1

    {loop, out} =
      if byte == ?/,
        do: {current &&& matcher.rest, inside <<< 1},
        else: {current &&& (matcher.star ||| matcher.rest), 0}

    next = closure(matcher, adv ||| loop ||| out)
    step(matcher, rest, next, inside ||| (next &&& matcher.dirs))
  end

  # The positions an empty match reaches: from a set bit at a skippable
  # position, every position through the end of its run of skippable ones.
  # Adding the run's bits carries a set bit to the run's end; the bits the
  # addition flips are those positions.
  defp closure(%{skip: skip}, bits), do: bits ||| bxor((bits &&& skip) + skip, skip)

  defp positions({:literal, char}), do: for(<<byte <- char>>, do: {:byte, byte})
  defp positions(token), do: [token]

  # The bytes a class matches, as bits: those `pattern/1`'s regular
  # expression matches it with.
  defp class_bytes(class) do
    ("[" <> class <> "]")
    |> Regex.compile!()
    |> Regex.scan(:binary.list_to_bin(Enum.to_list(0..255)), return: :index)
    |> Enum.reduce(0, fn [{byte, 1}], set -> set ||| 1 <<< byte end)
  end

  # A glob as tokens; one whose translation isn't a valid regular expression
  # (a class such as `[z-a]`) is taken literally.
  defp tokens(glob) do
    tokens = translate(glob, [], true)

    case Regex.compile("^(?:#{regex(tokens)})$") do
      {:ok, _} -> tokens
      {:error, _} -> for <<char::utf8 <- glob>>, do: {:literal, <<char::utf8>>}
    end
  end

  defp regex(tokens) do
    Enum.map_join(tokens, fn
      {:literal, char} -> escape(char)
      {:class, class} -> "[" <> class <> "]"
      :one -> "[^/]"
      :star -> "[^/]*"
      :rest -> ".*"
      :dirs -> "(?:.*/)?"
    end)
  end

  @doc "The pattern for a project (or its id), as `pattern/1`: the same for every project for now."
  def pattern_for_project(_project), do: pattern(@globs)

  @doc "Whether a path is excluded by a pattern from `pattern/1`."
  def excluded?(nil, _path), do: false
  def excluded?(pattern, path) when is_binary(pattern), do: pattern |> Regex.compile!() |> Regex.match?(path)
  def excluded?(%Regex{} = regex, path), do: Regex.match?(regex, path)

  @doc "A compiled `pattern/1`, for matching many paths."
  def compile(nil), do: nil
  def compile(pattern), do: Regex.compile!(pattern)

  # `at_segment_start` is whether the next character begins a path segment,
  # which is where `**/` and `/**` have their directory meaning. Tokens
  # accumulate in reverse.
  defp translate("", acc, _at_segment_start), do: Enum.reverse(acc)

  defp translate("**/" <> rest, acc, true), do: translate(rest, [:dirs | acc], true)
  defp translate("**", acc, true), do: Enum.reverse([:rest | acc])
  defp translate("**" <> rest, acc, false), do: translate(rest, [:star | acc], false)
  defp translate("*" <> rest, acc, _), do: translate(rest, [:star | acc], false)
  defp translate("?" <> rest, acc, _), do: translate(rest, [:one | acc], false)
  defp translate("/" <> rest, acc, _), do: translate(rest, [{:literal, "/"} | acc], true)

  defp translate("\\" <> <<char::utf8, rest::binary>>, acc, _),
    do: translate(rest, [{:literal, <<char::utf8>>} | acc], false)

  defp translate("[" <> rest = glob, acc, _) do
    case String.split(rest, "]", parts: 2) do
      [class, rest] when class != "" ->
        class =
          case class do
            "!" <> negated -> "^" <> escape_class(negated)
            "^" <> negated -> "^" <> escape_class(negated)
            class -> escape_class(class)
          end

        translate(rest, [{:class, class} | acc], false)

      _ ->
        <<char::utf8, rest::binary>> = glob
        translate(rest, [{:literal, <<char::utf8>>} | acc], false)
    end
  end

  defp translate(<<char::utf8, rest::binary>>, acc, _), do: translate(rest, [{:literal, <<char::utf8>>} | acc], false)

  defp escape_class(class), do: String.replace(class, ["\\", "[", "^"], &("\\" <> &1))

  # Only the metacharacters both RE2 and PCRE know: RE2 rejects escaped
  # letters, digits and spaces.
  defp escape(text),
    do: String.replace(text, [".", "^", "$", "|", "?", "*", "+", "(", ")", "[", "]", "{", "}", "\\"], &("\\" <> &1))
end
