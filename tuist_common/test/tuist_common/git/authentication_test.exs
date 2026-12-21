defmodule TuistCommon.Git.AuthenticationTest do
  use ExUnit.Case, async: true

  alias TuistCommon.Git.Authentication

  test "rewrites GitHub secure shell URLs to https" do
    for url <- [
          "git@github.com:happn-app/AsyncOperationResult.git",
          "ssh://git@github.com/happn-app/AsyncOperationResult.git"
        ] do
      {rewritten_url, 0} =
        System.cmd(
          "git",
          Authentication.config_args(nil) ++ ["ls-remote", "--get-url", url]
        )

      assert String.trim(rewritten_url) ==
               "https://github.com/happn-app/AsyncOperationResult.git"
    end
  end

  test "does not expose the token in Git command arguments or environment" do
    token = "secret-token"
    tmp_dir = Path.join(System.tmp_dir!(), "tuist-git-auth-#{System.unique_integer([:positive])}")

    File.mkdir_p!(tmp_dir)

    credentials_dir =
      Authentication.with_github_token(tmp_dir, token, fn credentials ->
        refute Enum.any?(Authentication.config_args(credentials), &String.contains?(&1, token))

        refute Enum.any?(Authentication.command_env(credentials), fn {_name, value} ->
                 String.contains?(value, token)
               end)

        assert File.read!(credentials.token_path) == token
        credentials.directory
      end)

    refute File.exists?(credentials_dir)
    File.rm_rf!(tmp_dir)
  end

  describe "credential helper scope" do
    setup do
      tmp_dir =
        Path.join(System.tmp_dir!(), "tuist-git-auth-#{System.unique_integer([:positive])}")

      File.mkdir_p!(tmp_dir)
      on_exit(fn -> File.rm_rf!(tmp_dir) end)
      %{tmp_dir: tmp_dir}
    end

    # The global config holds a helper that answers for every host, as a
    # machine-wide helper would, to check that it is cleared too.
    test "answers only for github.com over https", %{tmp_dir: tmp_dir} do
      global_config = Path.join(tmp_dir, "gitconfig")

      File.write!(global_config, """
      [credential]
        helper = "!f() { echo username=inherited; echo password=inherited; }; f"
      """)

      Authentication.with_github_token(tmp_dir, "secret-token", fn credentials ->
        env = [{"GIT_CONFIG_GLOBAL", global_config} | Authentication.command_env(credentials)]

        for url <- [
              "https://github.com/tuist/tuist.git",
              "https://GitHub.com/tuist/tuist"
            ] do
          assert credential_fill(credentials, url, env) =~ "password=secret-token", url
        end

        for url <- [
              "https://evil.example/x.git",
              "https://github.com.evil.example/x.git",
              "https://github.com@evil.example/x.git",
              "https://github.com:8443/x.git",
              "http://github.com/x.git"
            ] do
          refute credential_fill(credentials, url, env) =~ "password=", url
        end
      end)
    end

    # A mirrored package's .gitmodules can name any host, and the same helper
    # runs for `git submodule update`.
    test "does not send the token to another host that asks for credentials", %{tmp_dir: tmp_dir} do
      {:ok, listener} =
        :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true, ip: {127, 0, 0, 1}])

      {:ok, port} = :inet.port(listener)
      test_pid = self()

      Task.start_link(fn -> answer_with_basic_challenge(listener, test_pid) end)

      Authentication.with_github_token(tmp_dir, "secret-token", fn credentials ->
        {_output, status} =
          System.cmd(
            "git",
            Authentication.config_args(credentials) ++
              ["ls-remote", "http://127.0.0.1:#{port}/attacker/dependency.git"],
            stderr_to_stdout: true,
            env: Authentication.command_env(credentials)
          )

        refute status == 0
      end)

      :gen_tcp.close(listener)
      requests = collect_requests([])

      assert requests != []
      refute Enum.any?(requests, &(&1 =~ ~r/^authorization:/im))
    end
  end

  defp credential_fill(credentials, url, env) do
    {output, _status} =
      System.cmd(
        "sh",
        ["-c", "printf 'url=%s\\n\\n' \"$0\" | git \"$@\"", url] ++
          Authentication.config_args(credentials) ++ ["credential", "fill"],
        stderr_to_stdout: true,
        env: env
      )

    output
  end

  defp answer_with_basic_challenge(listener, test_pid) do
    case :gen_tcp.accept(listener) do
      {:ok, socket} ->
        send(test_pid, {:request, read_request_head(socket, "")})

        :gen_tcp.send(
          socket,
          "HTTP/1.1 401 Unauthorized\r\nWWW-Authenticate: Basic realm=\"x\"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        )

        :gen_tcp.close(socket)
        answer_with_basic_challenge(listener, test_pid)

      {:error, _reason} ->
        :ok
    end
  end

  defp read_request_head(socket, received) do
    if String.contains?(received, "\r\n\r\n") do
      received
    else
      case :gen_tcp.recv(socket, 0, 5_000) do
        {:ok, data} -> read_request_head(socket, received <> data)
        {:error, _reason} -> received
      end
    end
  end

  defp collect_requests(requests) do
    receive do
      {:request, request} -> collect_requests([request | requests])
    after
      0 -> Enum.reverse(requests)
    end
  end
end
