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

  test "hides secrets a tool printed" do
    for {message, expected} <- [
          {"fatal: unable to access 'https://user:S3CRET@github.com/a/b/': 403",
           "fatal: unable to access 'https://[REDACTED]@github.com/a/b/': 403"},
          {"fatal: unable to access 'https://user:S3CRETS3C... (truncated)",
           "fatal: unable to access 'https://user:[REDACTED] (truncated)"},
          {"remote: gh" <> "p_S3CRETS3CRET is expired", "remote: [REDACTED] is expired"},
          {"Request failed: Bearer ey" <> "JS3CRETS3.eyJS3CRET.S3CRET", "Request failed: Bearer [REDACTED]"},
          {"export VERCEL_BYPASS_TOKEN=S3CRET done", "export VERCEL_BYPASS_TOKEN=[REDACTED] done"},
          {"export API_KEY=\"S3CRET two\" done", "export API_KEY=[REDACTED] done"},
          {~s({"access_token": "S3CRET", "id": 1}), ~s({"access_token": [REDACTED], "id": 1})},
          {"X-Api-Key: S3CRETS3CRETS3CRET", "X-Api-Key: [REDACTED]"},
          {"usage: login --password S3CRET --verbose", "usage: login --password [REDACTED] --verbose"},
          {"Authorization: token S3CRETS3CRET", "Authorization: token [REDACTED]"},
          {"> Authorization: Bearer SECRETSECRET", "> Authorization: Bearer [REDACTED]"},
          {"clone 'https://user:1234-S3CRET... (truncated)", "clone 'https://user:[REDACTED] (truncated)"},
          {"export API_TOKEN\\=S3CRET done", "export API_TOKEN\\=[REDACTED] done"},
          {"    API_TOKEN = S3CRET", "    API_TOKEN = [REDACTED]"},
          {"https%3A%2F%2Fuser%3Agh" <> "p_S3CRETS3CRET%40github.com", "https%3A%2F%2Fuser%3A[REDACTED]%40github.com"},
          {"PUT https://s3.dev/a?partNumber=1&X-Amz-Signature=S3CRET&b=2 failed",
           "PUT https://s3.dev/a?partNumber=1&X-Amz-Signature=[REDACTED]&b=2 failed"},
          {"GET https://a.dev/c?sp=r&sig=S3CRET%3D failed", "GET https://a.dev/c?sp=r&sig=[REDACTED] failed"},
          # `tuist runner secret set`
          {~s|operationID: setSecret, operationInput: Input(name: "NPM", value: "S3CRET, request: S3CRET"), request: PUT /a|,
           "operationID: setSecret, operationInput: [REDACTED]"},
          {~s|password="abc, operationInput: Input(name: "NPM", value: "S3CRET")|, "password=[REDACTED]"},
          {"https://a.dev?sig=a/S3CRET&user=me@x.com failed", "https://[REDACTED]@x.com failed"},
          {~s({"password":"ab\\"cd S3CRET"}), "{\"password\":[REDACTED]}"},
          {"The command 'xcodebuild test API_TOKEN=S3CRET' terminated with the code 65",
           "The command 'xcodebuild test [REDACTED]' terminated with the code 65"}
        ] do
      assert CommandLine.redact_error_message(message, "install") == expected
      assert CommandLine.redact_error_message(expected, "install") == expected
    end

    for message <- [
          "Could not connect to https://tuist.dev:8080/api: timed out",
          "Could not open https://tuist.dev/app?design=1&signing=2",
          # What the CLI already redacted.
          "PUT https://s3.dev/a?X-Amz-Signature=REDACTED&b=2, operationInput: [REDACTED], request: PUT /a",
          "Failed to clone ssh://git@github.com/tuist/tuist.git",
          "error: unexpected token: expected '}'",
          "The token is invalid or expired. Run tuist auth login",
          "Unknown option '--token'",
          "Couldn't resolve https://github.com: basic authentication required",
          "Target App-3 has 12 duplicated keys in Sources/TokenStore.swift:42:10",
          "Missing expected argument '--token <token>'",
          "The option --token is required",
          ~s({"token": null, "id": 1})
        ] do
      assert CommandLine.redact_error_message(message, "install") == message
    end

    huge = String.duplicate("token:token=S3CRET\"://a:", 200_000)
    refute CommandLine.redact_error_message(huge, "install") =~ "S3CRET"
  end

  test "hides an environment variable's value that a tool printed alone" do
    for command_line <- ["sandbox exec id --env A=S3CRET --env B=true", ~w(sandbox exec id --env A=S3CRET --env B=true)] do
      assert CommandLine.redact_error_message("bad S3CRET, true", command_line) == "bad [REDACTED], true"
    end
  end

  test "redacting an error message again changes nothing" do
    message = "The command 'xcodebuild test DIR=build' terminated with the code 65:\nbuild/build failed"
    redacted = CommandLine.redact_error_message(message, "xcodebuild test DIR=build")

    assert CommandLine.redact_error_message(redacted, "xcodebuild test DIR=[REDACTED]") == redacted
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
