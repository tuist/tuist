defmodule Tuist.CommandEvents.CommandLine do
  @moduledoc """
  Hides the values on a reported command line that can be secrets, such as
  `--password`, a sandbox's `--env NAME=VALUE`, a forwarded command, or an
  Xcode build setting. Everyone who can read a run reads its command line: for a
  public project, everyone.

  Values are hidden unless they are known to be harmless, so an option this
  module does not know shows its name only. The CLI applies the same rules before
  it uploads a run (`CommandLineRedactor.swift`; keep the lists in sync). They
  run here as well for older CLIs, and on reads for the runs already stored.
  """

  @placeholder "[REDACTED]"

  # Commands whose operands are targets, schemes, paths and build settings. The
  # operands of any other command are hidden after its subcommand.
  @commands_with_visible_operands MapSet.new(~w(
    build cache clean coverage dump edit generate graph hash inspect install
    migration registry setup share teardown test xcodebuild
  ))

  # Options of those commands whose values are never secrets.
  @options_with_visible_values MapSet.new(~w(
    -p --path -P --project -C --configuration --configurations --skip-configurations --filter-configurations
    --scheme --platform --platforms --device --os --destination --derived-data-path
    -T --result-bundle-path --test-plan --test-targets --skip-test-targets --cache-profile
    --build-output-path --output-path --run-report-path --format --page --page-size --retry-count
    --git-branch --git-ref --branch --commit --status --sort-by --sort-order --inspect-mode --mode
    --shard-index --shard-total --shard-min --shard-max --shard-max-duration --shard-granularity
    --shard-reference --shard-plan-id --shard-archive-path
    -scheme -project -workspace -target -configuration -destination -sdk -arch -testPlan -xctestrun
    -only-testing -skip-testing -only-test-configuration -skip-test-configuration
    -derivedDataPath -resultBundlePath -archivePath -exportPath -exportOptionsPlist
    -clonedSourcePackagesDirPath -packageCachePath -xcconfig -toolchain -jobs -resultBundleVersion
    -test-iterations -parallel-testing-enabled -parallel-testing-worker-count
    -maximum-parallel-testing-workers -maximum-concurrent-test-simulator-destinations
    -enableCodeCoverage -destination-timeout
  ))

  # Options that take no value, so the argument after them is an operand.
  @switches MapSet.new(~w(
    -c -d -m -n -o -t -u --force-refresh --lines --remote --skip-macro-support-targets
    --binary-cache --no-binary-cache --build-only --clean --external-only --generate --generate-only --json
    --no-open --no-selective-testing --no-snapshots --no-upload --only-current-directory --open --permanent
    --print-hashes --quiet --rosetta --selective --shard-skip-upload --skip-external-dependencies
    --skip-quarantine --skip-ui-tests --skip-unit-tests --snapshots --update --upload --verbose
    --without-building
    -allTargets -allowProvisioningDeviceRegistration -allowProvisioningUpdates
    -disable-concurrent-destination-testing -disableAutomaticPackageResolution -exportArchive -hideShellScriptEnvironment -json
    -onlyUsePackageVersionsFromResolvedFile -quiet -resolvePackageDependencies -retry-tests-on-failure
    -run-tests-until-failure -showBuildSettings -showBuildTimingSummary -skipMacroValidation
    -skipPackagePluginValidation -skipPackageSignatureValidation -skipPackageUpdates
    -skipUnavailableActions -verbose
  ))

  @xcodebuild_actions ~w(
    analyze archive build build-for-testing clean docbuild install installsrc test test-without-building
  )

  # `NAME=`, or `NAME[sdk=iphoneos*]=`.
  @build_setting ~r/\A[A-Za-z_][A-Za-z0-9_]*(\[[^\]]*\])*=/

  # The rest of `platform=iOS Simulator, name=iPhone 17` when a space follows the comma.
  @destination_key ~r/\A(platform|name|OS|arch|id|variant)=(?!.*:\/\/)/

  @harmless_values ~w(YES NO true false)

  # Secrets in what a tool printed, which the command line says nothing about: the
  # input of a failed server request (`operationInput`), which holds the secret of
  # `tuist runner secret set`, a URL's signature, a private key, a URL's userinfo
  # (also when the message was cut inside it), known token formats, an
  # authorization header, and values with a secret's name. The first two come first,
  # because the others can hide the text they look for, but not the secret after
  # it. The CLI has those two in `CredentialRedactor.swift`. The first group stays.
  # Quantifiers are possessive or bounded, because a regex that reaches its
  # backtracking limit raises.
  @secret_names "password|passwd|passphrase|token|secret|api[_-]?key|access[_-]?key|private[_-]?key|credential"
  @secrets_in_output ~S"""
                     (operationInput: )(?!\[REDACTED\]).*+
                     (?i)((?:[?&;]|\\u0026)(?:[\w.-]{0,64}signature|sig)=)(?!REDACTED)[^&#\s"\x27\\<>]++
                     (-----BEGIN [A-Z ]{0,40}PRIVATE KEY).*+
                     (://)(?!git@)[^/\s@"]++(?=@)
                     (://[^/\s:@\["]{1,255}:)(?![0-9]{1,5}\.{0,3}(?:[^\w.~%!$&*+=-]|$))[^/\s@"]++(?!@)
                     ()(?:\b|(?<=_)|(?<=%[0-9A-Fa-f]{2}))(?:gh[pousr]_|github_pat_|glpat-|npm_(?!config|lifecycle|package|node|execpath|command)|xox[abeprs]-|xapp-|sk-|[rs]k_live_|[rs]k_test_|AKIA|ASIA|AIza|ATATT|ATCTT|ATBB|tuist_[0-9a-f]{8}-)[A-Za-z0-9_-]{8,}+
                     ()(?:\b|(?<=_)|(?<=%[0-9A-Fa-f]{2}))eyJ[A-Za-z0-9_-]{8,}+[A-Za-z0-9_.-]*+
                     (?i)(\bauthorization: ?(?:bearer|basic|token) )[^\s"\x27]++
                     (?i)(\b(?:bearer|basic) )(?=\S{0,200}[0-9])[A-Za-z0-9._~+/=-]{8,}+
                     (?i)((?:KEYS)[a-z0-9_-]{0,40}(?:\\?=| = |\\?"\s?:\s?))(?=\S)(?!\[REDACTED\])(?!(?:null|nil|true|false)(?![^\s,}\])]))(?:\\"(?:[^"\\]++|\\(?!"))*+(?:\\")?|"(?:[^"\\]++|\\.)*+"?|\x27[^\x27]*+\x27?|\S++)
                     (?i)((?:KEYS)[a-z0-9_-]{0,40}: ?)(?!\S{0,200}(?:://|\.[a-z]{1,10}(?::|\s|$)))(?=\S{0,200}[0-9])\S{16,}+
                     (?i)(--[a-z-]{0,40}(?:KEYS)[a-z-]{0,40} )(?=[^\s<\[-])(?!(?:is|to|or|and|must|was|with|for|requires?|option|flag|argument|cannot)(?=[\s.,;:]|$))\S++
                     """
                     |> String.split("\n", trim: true)
                     |> Enum.map(&(&1 |> String.replace("KEYS", @secret_names) |> Regex.compile!("s")))

  # Shorter values would mangle an error message without hiding anything.
  @minimum_hidden_length 4

  @doc """
  Returns the command line as one string, with possible secrets replaced.

  Takes the argument list a CLI reports, or the space-joined string that is
  stored. The string has lost where each argument ends, so there everything after
  a hidden value stays hidden until the next option in the list above.
  """
  def redact(command_line) do
    {redacted, _hidden} = split(command_line)
    redacted
  end

  @doc """
  Replaces the secrets of `command_line` in the error message of its run, any
  child command line in it (a failed process reports its own arguments), and what
  looks like a secret in the output of a tool.
  """
  def redact_error_message(message, command_line) when is_binary(message) do
    {_redacted, hidden} = split(command_line)

    run? = run?(command_line)

    message =
      hidden
      # A tool can print the value of `--env NAME=VALUE` alone.
      |> Enum.flat_map(&[&1 | &1 |> String.split("=", parts: 2) |> tl()])
      |> Enum.reject(&(byte_size(&1) < @minimum_hidden_length or &1 in @harmless_values))
      |> Enum.uniq()
      |> Enum.sort_by(&byte_size/1, :desc)
      |> Enum.reduce(hide_child_commands(message, run?), &String.replace(&2, &1, @placeholder))

    @secrets_in_output
    |> Enum.reduce(message, &Regex.replace(&1, &2, "\\1#{@placeholder}"))
    # A placeholder in a child command's name ends the name, so that redacting the
    # result again changes nothing.
    |> hide_child_commands(run?)
  end

  def redact_error_message(message, _command_line), do: message

  defp run?(["run" | _]), do: true
  defp run?(command_line) when is_binary(command_line), do: command_line |> String.split() |> run?()
  defp run?(_command_line), do: false

  defp hide_child_commands(message, run?) do
    # The output of an app started by `tuist run` can hold this text as well.
    [before | commands] = String.split(message, "The command '", if(run?, do: [parts: 2], else: []))
    Enum.join([before | Enum.map(commands, &hide_child_command(&1, run?))], "The command '")
  end

  # CLIs since 4.216.0 report `tuist run` without the app's arguments, so nothing
  # says which words of the app's command line and output are secrets.
  defp hide_child_command(message, run?) do
    case String.split(message, "' terminated", parts: 2) do
      [command, rest] ->
        "#{child_command_name(command, run?)}' terminated#{if run?, do: hide_output(rest), else: rest}"

      # The message was cut inside the command.
      [command] ->
        child_command_name(command <> " ", run?)
    end
  end

  defp hide_output(rest) do
    [exit_code] = Regex.run(~r/\A( with the code -?\d+)?/, rest, capture: :first)
    if exit_code == rest, do: rest, else: "#{exit_code}:\n#{@placeholder}"
  end

  # What failed, such as `swift package resolve`, without its other arguments.
  defp child_command_name(command, run?) do
    visible = if run?, do: 1, else: 3
    words = String.split(command, " ", parts: visible + 1)
    name = words |> Enum.take(visible) |> Enum.take_while(&(&1 =~ ~r/\A[A-Za-z\/][A-Za-z0-9._\/-]*\z/))
    if name == words, do: command, else: Enum.join(name ++ [@placeholder], " ")
  end

  defp split(arguments) when is_list(arguments), do: run(arguments, false)
  defp split(arguments) when is_binary(arguments), do: arguments |> String.split() |> run(true)
  defp split(arguments), do: {arguments, []}

  defp run(arguments, joined?) do
    state = %{
      joined?: joined?,
      operands?: MapSet.member?(@commands_with_visible_operands, List.first(arguments)),
      run?: List.first(arguments) == "run",
      # What the next argument is: nil for an operand, or the option it is the value of.
      option: nil,
      # In a joined command line, whether the hidden value may still continue.
      hiding?: false,
      output: [],
      hidden: []
    }

    state = arguments |> Enum.with_index() |> Enum.reduce(state, &argument/2)
    {state.output |> Enum.reverse() |> Enum.join(" "), state.hidden}
  end

  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp argument({argument, index}, state) do
    {name, separator, value} = split_option(argument)
    known_option? = state.operands? and (visible_value?(name) or MapSet.member?(@switches, name))
    # A shell snippet in a joined command line has options such as `-u` or `-p` of its own.
    ends_hiding? = known_option? and not (name =~ ~r/\A-[A-Za-z]\z/)

    cond do
      # `tuist run` forwards the app's arguments, so newer CLIs report only its name.
      state.run? and index > 0 ->
        hide(state, argument)

      # A command to run elsewhere, or an app's arguments.
      state.option == :forwarded ->
        hide(state, argument)

      argument == @placeholder ->
        show(%{state | hiding?: false}, argument)

      argument == "--" and not state.operands? ->
        %{show(state, argument) | option: :forwarded, hiding?: false}

      state.hiding? and not ends_hiding? ->
        hide(state, argument)

      argument == "--" ->
        show(state, argument)

      # The command and its subcommand.
      index < 2 and is_nil(state.option) and argument =~ ~r/\A[A-Za-z][A-Za-z0-9._\/-]*\z/ ->
        show(state, argument)

      # A lone dash is a word of a name such as `App - Staging`.
      String.starts_with?(argument, "-") and argument != "-" ->
        option(%{state | hiding?: false}, argument, name, separator, value)

      true ->
        operand(state, argument)
    end
  end

  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp option(state, argument, name, separator, value) do
    visible_value? = state.operands? and visible_value?(name)

    cond do
      # An unknown single-dash option can have its value attached, as in `-ps3cret`.
      not (visible_value? or name =~ ~r/\A--[A-Za-z][A-Za-z0-9-]*\z/ or
               (state.operands? and name =~ ~r/\A-[A-Za-z][A-Za-z0-9-]*\z/)) ->
        hide(state, argument)

      MapSet.member?(@switches, argument) ->
        show(state, argument)

      separator == "" ->
        %{show(state, argument) | option: name}

      value == @placeholder or value in @harmless_values or (visible_value? and plain?(value)) ->
        show(state, argument)

      true ->
        hide(state, value, name <> separator)
    end
  end

  # `platform=iOS Simulator,name=iPhone 17` is one argument, but several words of a joined command line.
  defp operand(%{option: option, operands?: true} = state, argument) when option in ["-destination", "--destination"] do
    if String.contains?(argument, "://"),
      do: hide(state, argument),
      else: %{show(state, argument) | option: if(state.joined?, do: :destination)}
  end

  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp operand(%{option: option} = state, argument) do
    operand? = state.operands? and is_nil(option)

    cond do
      option == :destination and argument =~ @destination_key ->
        %{show(state, argument) | option: :destination}

      state.operands? and option in [nil, :destination, :empty_setting] and build_setting?(argument) ->
        build_setting(state, argument)

      option == :empty_setting and argument in @xcodebuild_actions ->
        show(state, argument)

      option == :destination and not String.contains?(argument, "://") ->
        %{show(state, argument) | option: :destination}

      argument in @harmless_values ->
        show(state, argument)

      plain?(argument) and (operand? or (state.operands? and visible_value?(option))) ->
        show(state, argument)

      true ->
        hide(state, argument)
    end
  end

  defp build_setting(state, argument) do
    [name] = Regex.run(@build_setting, argument, capture: :first)
    value = binary_part(argument, byte_size(name), byte_size(argument) - byte_size(name))

    cond do
      value == @placeholder or value in @harmless_values -> show(state, argument)
      # When joined, the value can have started with a space, so the next word may belong to it.
      value == "" -> %{show(state, argument) | option: if(state.joined?, do: :empty_setting)}
      true -> hide(state, value, name)
    end
  end

  defp show(state, argument), do: %{state | output: [argument | state.output], option: nil}

  defp hide(state, value, prefix \\ "") do
    # Consecutive hidden arguments show as one.
    continues? = prefix == "" and match?([_ | _], state.output) and String.ends_with?(hd(state.output), @placeholder)

    %{
      state
      | output: if(continues?, do: state.output, else: [prefix <> @placeholder | state.output]),
        hidden: [value | state.hidden],
        option: if(state.option == :forwarded, do: :forwarded),
        hiding?: state.joined?
    }
  end

  # `--option=value`, or `-only-testing:Target/Suite`.
  defp split_option("-" <> _ = argument) do
    case Regex.run(~r/\A([^=:]*)([=:])(.*)\z/s, argument) do
      [_, name, separator, value] -> {name, separator, value}
      nil -> {argument, "", ""}
    end
  end

  defp split_option(argument), do: {argument, "", ""}

  defp visible_value?(option), do: MapSet.member?(@options_with_visible_values, option)

  defp build_setting?(argument), do: argument =~ @build_setting

  # A URL can carry credentials, and `NAME=VALUE` anything.
  defp plain?(value), do: not String.contains?(value, ["=", "://", "\n", "\r"])
end
