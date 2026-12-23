defmodule Tuist.CommandEvents.CommandLineTest do
  use ExUnit.Case, async: true

  alias Tuist.CommandEvents.CommandLine

  # Keep in sync with CommandLineRedactorTests.swift.
  @visible [
    ~w(generate App AppTests --no-open),
    ~w(generate --no-open App),
    ~w(generate --configuration DebugStaging --path ./App),
    ~w(cache warm App --external-only --cache-profile only-external),
    ~w(cache --print-hashes App),
    ~w(test App --test-targets AppTests/LoginTests --device=iPhone --retry-count 2),
    ~w(test --without-building --shard-index 0),
    ~w(build App -- -quiet -jobs 4),
    ~w(inspect bundle App.ipa --json),
    ~w(xcodebuild -workspace App.xcworkspace build -scheme App -allowProvisioningUpdates),
    ~w(xcodebuild test -only-testing:AppTests/LoginTests -enableCodeCoverage YES CODE_SIGNING_ALLOWED=NO),
    ["xcodebuild", "test", "-destination", "platform=iOS Simulator,name=iPhone 17", "-scheme", "App"],
    ~w(xcodebuild build CODE_SIGN_IDENTITY= CODE_SIGNING_REQUIRED=NO -scheme App),
    ~w(xcodebuild CODE_SIGN_IDENTITY= build -scheme App),
    ["xcodebuild", "build", "-scheme", "App - Staging build", "-configuration", "Debug"],
    ["xcodebuild", "test", "-destination", "platform=iOS Simulator,name=Bob - iPhone", "-scheme", "App"],
    ["xcodebuild", "test", "-destination", "platform=iOS Simulator, name=iPhone 17, OS=26.0", "-scheme", "App"],
    ~w(clean --remote dependencies),
    ~w(project show),
    ~w(auth login),
    []
  ]

  @hidden [
    {["auth", "login", "--email", "a@b.c", "--password", "S3CRET one"],
     "auth login --email [REDACTED] --password [REDACTED]"},
    {["auth", "login", "--password=S3CRET"], "auth login --password=[REDACTED]"},
    {["sandbox", "exec", "id", "--env", "A=S3CRET", "--env", "B=S3CRET", "--", "curl", "-H", "S3CRET"],
     "sandbox exec [REDACTED] --env [REDACTED] --env [REDACTED] -- [REDACTED]"},
    {["exec", "--", "mysql", "-pS3CRET"], "exec -- [REDACTED]"},
    {["simulator", "type", "S3CRET"], "simulator type [REDACTED]"},
    {["gradle", "build", "-Ptoken=S3CRET", "-P", "token=S3CRET"], "gradle build [REDACTED]"},
    {["run", "App", "--", "--token", "S3CRET"], "run [REDACTED]"},
    {["xcodebuild", "build", "API_KEY=S3CRET a -b", "-scheme", "App", "K[sdk=iphone*]=S3CRET"],
     "xcodebuild build API_KEY=[REDACTED] -scheme App K[sdk=iphone*]=[REDACTED]"},
    {["test", "App", "--", "-authenticationKeyID", "S3CRET", "OTHER_SWIFT_FLAGS=-DKEY=S3CRET"],
     "test App -- -authenticationKeyID [REDACTED] OTHER_SWIFT_FLAGS=[REDACTED]"},
    {["run", "App", "-p", "S3CRET", "--mode", "S3CRET"], "run [REDACTED]"},
    {["exec", "sshpass", "-p", "S3CRET"], "exec sshpass [REDACTED]"},
    {["build", "--unknown-option", "S3CRET"], "build --unknown-option [REDACTED]"},
    {["generate", "--path", "https://user:S3CRET@tuist.dev"], "generate --path [REDACTED]"},
    {["share", "https://tuist.dev/?token=S3CRET"], "share [REDACTED]"}
  ]

  test "shows the command lines people look up runs by" do
    for arguments <- @visible do
      joined = Enum.join(arguments, " ")
      assert CommandLine.redact(arguments) == joined
      assert CommandLine.redact(joined) == joined
    end
  end

  test "hides values that can be secrets" do
    for {arguments, expected} <- @hidden do
      assert CommandLine.redact(arguments) == expected
      # Reading a run redacts what was redacted when it was reported.
      assert CommandLine.redact(expected) == expected
      refute arguments |> Enum.join(" ") |> CommandLine.redact() =~ "S3CRET"
    end
  end

  test "hides every word of a value in a joined command line" do
    assert CommandLine.redact("auth login --password S3CRET S3CRET -S3CRET --S3CRET") ==
             "auth login --password [REDACTED]"

    assert CommandLine.redact("xcodebuild build KEY=-----BEGIN KEY-----\nS3CRET\n-----END KEY----- -scheme App") ==
             "xcodebuild build KEY=[REDACTED] -scheme App"

    assert CommandLine.redact("xcodebuild build KEY= S3CRET -scheme App") ==
             "xcodebuild build KEY= [REDACTED] -scheme App"

    assert CommandLine.redact("xcodebuild build HOOK=docker login -u me -p S3CRET -scheme App") ==
             "xcodebuild build HOOK=[REDACTED] -scheme App"
  end

  test "reads command lines that are missing or not valid text" do
    assert CommandLine.redact(nil) == nil
    assert CommandLine.redact("") == ""
    assert CommandLine.redact(<<"generate ", 255, " App">>) == <<"generate ", 255, " App">>
  end

  test "hides secrets in error messages" do
    arguments = ["xcodebuild", "build", "-scheme", "App", "API_KEY=S3CRET one"]

    message =
      "The command '/usr/bin/xcrun xcodebuild it's API_KEY=S3CRET one' terminated with the code 65:\nbad S3CRET one"

    for command_line <- [arguments, Enum.join(arguments, " ")] do
      redacted = CommandLine.redact_error_message(message, command_line)
      assert redacted =~ "The command '/usr/bin/xcrun xcodebuild [REDACTED]' terminated with the code 65:\nbad [REDACTED]"
      refute redacted =~ "S3CRET"
      assert CommandLine.redact_error_message("Scheme App not found", command_line) == "Scheme App not found"
    end

    assert CommandLine.redact_error_message("The command 'xcodebuild API_KEY=S3C... (truncated)", nil) ==
             "The command 'xcodebuild [REDACTED]"

    assert CommandLine.redact_error_message("The command 'swift package resolve' terminated with the code 1", "install") ==
             "The command 'swift package resolve' terminated with the code 1"

    # CLIs since 4.216.0 report only `run`.
    failed_app = "The command '/tmp/MyCLI login S3CRET' terminated with the code 1:\nThe command 'S3CRET' is unknown"

    for command_line <- ["run", ["run"], ["run", "Demo", "login", "S3CRET"]] do
      assert CommandLine.redact_error_message(failed_app, command_line) ==
               "The command '/tmp/MyCLI [REDACTED]' terminated with the code 1:\n[REDACTED]"
    end

    assert CommandLine.redact_error_message("The command '/tmp/MyCLI' terminated with the code 1", "run") ==
             "The command '/tmp/MyCLI' terminated with the code 1"

    assert CommandLine.redact_error_message(nil, arguments) == nil
    huge = "The command '" <> String.duplicate("S3CRET ", 1_000_000)
    assert CommandLine.redact_error_message(huge, ["test", "K=S3CRET"]) =~ ~r/\AThe command '[^S]*\z/
  end
end
