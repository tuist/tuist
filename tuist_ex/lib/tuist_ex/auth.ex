defmodule TuistEx.Auth do
  @moduledoc false

  alias TuistEx.Analytics.Config
  alias TuistEx.{HTTP, Lock}

  @github_identity_token_attempts 5

  def login(options \\ []) do
    environment = Keyword.get(options, :environment, &System.get_env/1)
    server_url = server_url(options, environment)
    email = Keyword.get(options, :email)
    password = Keyword.get(options, :password)

    credentials =
      cond do
        email || password ->
          password_login(server_url, email, password, options)

        continuous_integration?(environment) or amp_orb?(environment) or
            not is_nil(environment.("TUIST_OIDC_TOKEN")) ->
          provider_login(server_url, environment, options)

        true ->
          browser_login(server_url, options)
      end

    case Lock.with_lock(lock_path(server_url, environment), fn ->
           with {:ok, path} <- credentials_path(server_url, environment),
                do: save(path, Map.put(credentials, "origin", origin(server_url)))
         end) do
      :ok -> :ok
      {:error, reason} -> Mix.raise(reason)
    end
  end

  def token(options \\ []) do
    environment = Keyword.get(options, :environment, &System.get_env/1)

    case environment.("TUIST_TOKEN") do
      token when is_binary(token) and token != "" ->
        {:ok, token}

      _ ->
        server_url = server_url(options, environment)

        with {:error, reason} <- stored_token(server_url, environment),
             do: provider_token(server_url, environment, reason, options)
    end
  end

  def reporting_token(options \\ []) do
    environment = Keyword.get(options, :environment, &System.get_env/1)

    with {:ok, server_url} <- Config.resolve_url(options, environment) do
      if hosted_destination?(server_url) do
        __MODULE__.token(options)
      else
        self_hosted_reporting_token(server_url, environment, options)
      end
    end
  end

  defp self_hosted_reporting_token(server_url, environment, options) do
    case environment.("TUIST_TOKEN") do
      nil ->
        stored_or_network_token(server_url, environment, options)

      "" ->
        authenticated_reporting_token(server_url, environment, options)

      token when is_binary(token) ->
        if String.trim(token) == "",
          do: {:error, "TUIST_TOKEN must not be blank"},
          else: {:ok, token}

      _ ->
        {:error, "Invalid TUIST_TOKEN"}
    end
  end

  defp stored_or_network_token(server_url, environment, options) do
    with {:ok, path} <- credentials_path(server_url, environment) do
      case File.lstat(path) do
        {:ok, _} ->
          authenticated_reporting_token(server_url, environment, options)

        {:error, :enoent} ->
          provider_or_network_token(server_url, environment, options)

        {:error, _} ->
          {:error, "Could not read Tuist credentials. Sign in again or deliberately remove them."}
      end
    end
  end

  defp authenticated_reporting_token(server_url, environment, options) do
    case stored_token(server_url, environment) do
      {:error, reason} = error ->
        if oidc_supplied?(environment),
          do: provider_token(server_url, environment, reason, options),
          else: error

      result ->
        result
    end
  end

  def network_publishing?(options) do
    environment = Keyword.get(options, :environment, &System.get_env/1)

    with {:ok, server_url} <- Config.resolve_url(options, environment),
         false <- hosted_destination?(server_url),
         nil <- environment.("TUIST_TOKEN"),
         false <- oidc_supplied?(environment),
         {:ok, path} <- credentials_path(server_url, environment),
         {:error, :enoent} <- File.lstat(path) do
      network_token(server_url) == {:ok, nil}
    else
      _ -> false
    end
  end

  defp oidc_supplied?(environment) do
    amp_orb?(environment) or
      Enum.any?(
        ~w(TUIST_OIDC_TOKEN ACTIONS_ID_TOKEN_REQUEST_URL ACTIONS_ID_TOKEN_REQUEST_TOKEN
                          CIRCLE_OIDC_TOKEN_V2 CIRCLE_OIDC_TOKEN BITRISE_OIDC_ID_TOKEN
                          BITRISE_IDENTITY_TOKEN),
        &(not is_nil(environment.(&1)))
      )
  end

  defp provider_or_network_token(server_url, environment, options) do
    if oidc_supplied?(environment) do
      provider_token(server_url, environment, "Invalid OpenID Connect environment", options)
    else
      network_token(server_url)
    end
  end

  defp hosted_destination?(server_url) do
    host =
      server_url
      |> URI.parse()
      |> Map.fetch!(:host)
      |> String.downcase()
      |> String.trim_trailing(".")

    host in ["tuist.dev", "tuist.io", "cloud.tuist.io", "cloud.tuist.dev"] or
      String.ends_with?(host, ".tuist.dev") or String.ends_with?(host, ".tuist.io")
  end

  defp network_token(server_url) do
    if hosted_destination?(server_url) do
      {:error, "Credential-free publishing requires a configured self-hosted Tuist server URL."}
    else
      case HTTP.request(:get, server_url <> "/.well-known/tuist.json", nil) do
        {:ok, 200, %{"network_trusted_report_publishing" => true}} ->
          {:ok, nil}

        _ ->
          {:error,
           "This Tuist server requires authentication to publish reports. Sign in to continue."}
      end
    end
  end

  defp server_url(options, environment) do
    case Config.resolve_url(options, environment) do
      {:ok, url} -> url
      {:error, message} -> Mix.raise(message)
    end
  end

  defp password_login(server_url, email, password, options) do
    prompt = Keyword.get(options, :prompt, &default_prompt/1)
    email = email || prompt.(:email)
    password = password || prompt.(:password)

    case HTTP.request(:post, server_url <> "/api/auth", %{email: email, password: password}) do
      {:ok, 200, %{"access_token" => access, "refresh_token" => refresh}} ->
        %{"accessToken" => access, "refreshToken" => refresh}

      response ->
        request_error!("Email and password authentication", response)
    end
  end

  # Servers that support the standard device authorization flow (RFC 8628)
  # issue a short user code to type in the browser. Older servers answer 404
  # or 405, and the login falls back to opening a link with a client-chosen code.
  defp browser_login(server_url, options) do
    sleep = Keyword.get(options, :sleep, &Process.sleep/1)

    case HTTP.request(:post, server_url <> "/api/auth/device_codes", %{}) do
      {:ok, 200,
       %{"device_code" => code, "user_code" => user_code, "verification_uri" => uri} = body} ->
        # Servers that return `verification_uri_complete` open with the code filled in, for
        # the person to check against this one. Both addresses come from the server, so only a
        # web page on its own origin is opened.
        complete = same_origin(body["verification_uri_complete"], server_url)
        url = complete || same_origin(uri, server_url) || server_url <> "/auth/device"

        next =
          if complete,
            do: "Sign in in your browser if the page shows the same code.",
            else: "Enter it in your browser to approve this device."

        Mix.shell().info([
          "Your Tuist sign-in code:\n\n    ",
          :bright,
          user_code,
          :reset,
          "\n\n",
          next
        ])

        open_verification_url(url, options)
        interval = positive_integer(body["interval"], 1)
        attempts = max(div(positive_integer(body["expires_in"], 300), interval), 1)
        poll_device_code(server_url, code, sleep, interval * 1_000, attempts)

      {:ok, status, _} when status in [404, 405] ->
        link_login(server_url, sleep, options)

      response ->
        request_error!("Browser authentication", response)
    end
  end

  defp link_login(server_url, sleep, options) do
    code =
      Keyword.get(options, :device_code, fn ->
        Base.url_encode64(:crypto.strong_rand_bytes(24), padding: false)
      end).()

    open_verification_url(server_url <> "/auth/device_codes/#{code}?type=cli", options)
    poll_device_code(server_url, code, sleep, 1_000, 300)
  end

  # Browsers read "\\" as "/" and ignore some whitespace, so an address with either, or with
  # user info, could open a host other than the one parsed here.
  defp same_origin(url, server_url) when is_binary(url) do
    parsed = URI.parse(url)
    server = URI.parse(server_url)

    if not String.match?(url, ~r/[\\\x00-\x20\x7f]/) and is_nil(parsed.userinfo) and
         parsed.scheme in ["https", "http"] and
         {parsed.scheme, downcase(parsed.host), parsed.port} ==
           {server.scheme, downcase(server.host), server.port},
       do: url
  end

  defp same_origin(_url, _server_url), do: nil

  defp downcase(nil), do: nil
  defp downcase(host), do: String.downcase(host)

  defp open_verification_url(url, options) do
    Mix.shell().info("Opening #{url} to start authentication")

    case Keyword.get(options, :open_browser, &open_browser/1).(url) do
      :ok -> :ok
      {:error, reason} -> Mix.shell().info("Open the address above in a browser: #{reason}")
    end

    Mix.shell().info("Press Control-C to cancel.")
  end

  defp positive_integer(value, _default) when is_integer(value) and value > 0, do: value
  defp positive_integer(_value, default), do: default

  defp poll_device_code(_server_url, _code, _sleep, _interval, 0),
    do: Mix.raise("Tuist authentication timed out")

  defp poll_device_code(server_url, code, sleep, interval, attempts) do
    case HTTP.request(:get, server_url <> "/api/auth/device_code/#{code}") do
      {:ok, 200, %{"access_token" => access, "refresh_token" => refresh}} ->
        %{"accessToken" => access, "refreshToken" => refresh}

      {:ok, 202, _} ->
        sleep.(interval)
        poll_device_code(server_url, code, sleep, interval, attempts - 1)

      {:ok, status, _} when status >= 500 ->
        sleep.(interval)
        poll_device_code(server_url, code, sleep, interval, attempts - 1)

      {:error, _} ->
        sleep.(interval)
        poll_device_code(server_url, code, sleep, interval, attempts - 1)

      response ->
        request_error!("Browser authentication", response)
    end
  end

  defp provider_login(server_url, environment, options) do
    Mix.shell().info("Authenticating with OpenID Connect.")

    result =
      case identity_token(environment, options) do
        {:ok, identity_token} ->
          exchange(server_url, identity_token, environment)

        :unsupported ->
          {:error,
           "OpenID Connect authentication supports GitHub Actions, CircleCI, Bitrise, or a workload token supplied through TUIST_OIDC_TOKEN"}

        {:error, message} ->
          {:error, message}
      end

    case result do
      {:ok, access} -> %{"accessToken" => access}
      {:error, message} -> Mix.raise(message)
    end
  end

  defp provider_token(server_url, environment, reason, options) do
    with {:ok, source} <- identity_source(environment, options) do
      key = {__MODULE__, :provider_token, server_url, oidc_account(environment)}

      cached =
        case :persistent_term.get(key, nil) do
          {^source, access} -> access
          _ -> nil
        end

      if is_binary(cached) and not expired?(cached) do
        {:ok, cached}
      else
        case identity_token(environment, options) do
          {:ok, identity_token} ->
            with {:ok, access} <- exchange(server_url, identity_token, environment) do
              :persistent_term.put(key, {source, access})
              {:ok, access}
            end

          :unsupported ->
            {:error, reason}

          {:error, message} ->
            {:error, message}
        end
      end
    end
  end

  defp identity_source(environment, options) do
    cond do
      not is_nil(environment.("TUIST_OIDC_TOKEN")) ->
        with {:ok, identity} <- identity_token(environment, options),
             do: {:ok, {:supplied, :crypto.hash(:sha256, identity)}}

      truthy?(environment.("GITHUB_ACTIONS")) ->
        {:ok, :github_actions}

      truthy?(environment.("CIRCLECI")) ->
        {:ok, :circleci}

      truthy?(environment.("BITRISE_IO")) ->
        {:ok, :bitrise}

      amp_orb?(environment) ->
        {:ok, :amp_orb}

      true ->
        {:ok, :unsupported}
    end
  end

  defp oidc_account(environment) do
    case environment.("TUIST_OIDC_ACCOUNT") do
      nil ->
        nil

      value ->
        case String.trim(value) do
          "" -> nil
          account -> account
        end
    end
  end

  defp exchange(server_url, identity_token, environment) do
    body =
      case oidc_account(environment) do
        nil -> %{token: identity_token}
        account_handle -> %{token: identity_token, account_handle: account_handle}
      end

    case HTTP.request(:post, server_url <> "/api/auth/oidc/token", body) do
      {:ok, 200, %{"access_token" => access}} when is_binary(access) -> {:ok, access}
      response -> {:error, request_error("OpenID Connect authentication", response)}
    end
  end

  defp identity_token(environment, options) do
    cond do
      not is_nil(environment.("TUIST_OIDC_TOKEN")) ->
        environment.("TUIST_OIDC_TOKEN")
        |> String.trim()
        |> present("TUIST_OIDC_TOKEN is empty; fetch an identity token with audience 'tuist'")

      truthy?(environment.("GITHUB_ACTIONS")) ->
        github_identity_token(environment, Keyword.get(options, :sleep, &Process.sleep/1))

      truthy?(environment.("CIRCLECI")) ->
        present(
          environment.("CIRCLE_OIDC_TOKEN_V2") || environment.("CIRCLE_OIDC_TOKEN"),
          "CircleCI identity token is missing"
        )

      truthy?(environment.("BITRISE_IO")) ->
        present(
          environment.("BITRISE_OIDC_ID_TOKEN") || environment.("BITRISE_IDENTITY_TOKEN"),
          "Bitrise identity token is missing"
        )

      amp_orb?(environment) ->
        Keyword.get(options, :amp_identity_token, &amp_identity_token/0).()

      true ->
        :unsupported
    end
  end

  defp github_identity_token(environment, sleep) do
    with {:ok, request_url} <-
           present(
             environment.("ACTIONS_ID_TOKEN_REQUEST_URL"),
             "GitHub Actions requires id-token: write permission"
           ),
         {:ok, request_token} <-
           present(
             environment.("ACTIONS_ID_TOKEN_REQUEST_TOKEN"),
             "GitHub Actions requires id-token: write permission"
           ) do
      separator = if String.contains?(request_url, "?"), do: "&", else: "?"
      url = request_url <> separator <> "audience=tuist"
      request_github_identity_token(url, request_token, sleep, @github_identity_token_attempts)
    end
  end

  defp request_github_identity_token(url, request_token, sleep, attempts_left) do
    case HTTP.request(:get, url, nil, [{"authorization", "Bearer " <> request_token}]) do
      {:ok, 200, %{"value" => value}} when is_binary(value) ->
        {:ok, value}

      response ->
        if attempts_left > 1 and transient?(response) do
          sleep.(1_000 * 2 ** (@github_identity_token_attempts - attempts_left))
          request_github_identity_token(url, request_token, sleep, attempts_left - 1)
        else
          {:error, request_error("GitHub Actions identity token request", response)}
        end
    end
  end

  # Amp recommends an audience that names the relying service; the command line tool asks for the same one.
  defp amp_identity_token do
    case System.cmd("amp", ["orb", "id-token", "--audience", "https://tuist.dev"]) do
      {output, 0} -> present(String.trim(output), "amp orb id-token printed no identity token")
      {_output, status} -> {:error, "amp orb id-token failed with exit status #{status}"}
    end
  rescue
    error in ErlangError ->
      {:error, "Could not run amp orb id-token: #{Exception.message(error)}"}
  end

  defp transient?({:ok, status, _}), do: status == 429 or status >= 500
  defp transient?({:error, _}), do: true

  defp present(value, _message) when is_binary(value) and value != "", do: {:ok, value}
  defp present(_value, message), do: {:error, message}

  defp continuous_integration?(environment) do
    Enum.any?(["CI", "GITHUB_ACTIONS", "CIRCLECI", "BITRISE_IO"], &truthy?(environment.(&1)))
  end

  defp amp_orb?(environment), do: truthy?(environment.("AMP_ORB"))

  defp truthy?(value), do: value not in [nil, "", "0", "false", "FALSE"]

  defp default_prompt(:email) do
    case IO.gets("Email: ") do
      email when is_binary(email) -> String.trim(email)
      _ -> Mix.raise("Could not read email. Pass --email or use an interactive terminal")
    end
  end

  defp default_prompt(:password) do
    IO.write("Password: ")

    case :io.get_password() do
      password when is_list(password) -> to_string(password) |> String.trim_trailing("\n")
      _ -> Mix.raise("Could not read password. Pass --password or use an interactive terminal")
    end
  end

  defp open_browser(url) do
    command =
      case :os.type() do
        {:unix, :darwin} -> "open"
        {:unix, _} -> "xdg-open"
        _ -> nil
      end

    if command && System.find_executable(command) do
      case System.cmd(command, [url], stderr_to_stdout: true) do
        {_, 0} -> :ok
        {output, _} -> {:error, String.trim(output)}
      end
    else
      {:error, "No browser opener is available on this system"}
    end
  end

  defp stored_token(server_url, environment) do
    with {:ok, path} <- credentials_path(server_url, environment),
         {:ok, credentials} <- read(path),
         %{"accessToken" => access} <- credentials,
         true <- belongs?(credentials, server_url),
         false <- Map.get(credentials, "rejected", false),
         true <- is_binary(access) and String.trim(access) != "" do
      if expired?(access) do
        Lock.with_lock(lock_path(server_url, environment), fn ->
          with {:ok, current} <- read(path),
               %{"accessToken" => token} <- current,
               true <- belongs?(current, server_url),
               false <- Map.get(current, "rejected", false),
               true <- is_binary(token) and String.trim(token) != "" do
            if expired?(token), do: refresh(server_url, path, current), else: {:ok, token}
          else
            _ -> {:error, "Run `mix tuist.login` or set TUIST_TOKEN"}
          end
        end)
      else
        {:ok, access}
      end
    else
      _ -> {:error, "Run `mix tuist.login` or set TUIST_TOKEN"}
    end
  end

  # Files are named by host, so a project's `http://` URL or another port of the host finds the
  # same file and must not receive its tokens. Files without an origin are still served: Tuist CLI
  # 4.220 and earlier record none, so signing in again with them would not help.
  defp belongs?(%{"origin" => stored}, server_url) when is_binary(stored),
    do: stored == origin(server_url)

  defp belongs?(_credentials, _server_url), do: true

  # Scheme, host and port, in the form the CLI records in the file.
  defp origin(server_url) do
    uri = URI.parse(server_url)
    "#{uri.scheme}://#{credential_host(uri.host)}:#{uri.port}"
  end

  # Recording a cleartext origin would make the CLI, which refuses it to files without one, accept it.
  defp refreshed_origin(%{"origin" => stored}, _server_url), do: %{"origin" => stored}

  defp refreshed_origin(_current, "https://" <> _ = server_url),
    do: %{"origin" => origin(server_url)}

  defp refreshed_origin(_current, _server_url), do: %{}

  defp refresh(server_url, path, %{"refreshToken" => refresh} = current)
       when is_binary(refresh) do
    case HTTP.request(:post, server_url <> "/api/auth/refresh_token", %{refresh_token: refresh}) do
      {:ok, 200, %{"access_token" => access, "refresh_token" => new_refresh}}
      when is_binary(access) and access != "" and is_binary(new_refresh) and new_refresh != "" ->
        save(
          path,
          current
          |> refreshed_origin(server_url)
          |> Map.merge(%{"accessToken" => access, "refreshToken" => new_refresh})
        )

        {:ok, access}

      {:ok, 401, _} ->
        {:error, "Session expired. Run `mix tuist.login`"}

      {:ok, status, body} ->
        {:error, "Token refresh failed (#{status}): #{inspect(body)}"}

      {:error, reason} ->
        {:error, "Token refresh failed: #{inspect(reason)}"}
    end
  end

  defp refresh(_, _, _), do: {:error, "Session expired. Run `mix tuist.login`"}

  defp expired?(token) do
    with [_, payload, _] <- String.split(token, "."),
         {:ok, decoded} <- Base.url_decode64(payload, padding: false),
         {:ok, %{"exp" => expiration}} <- JSON.decode(decoded) do
      expiration <= System.system_time(:second) + 30
    else
      _ -> true
    end
  end

  defp read(path) do
    with {:ok, content} <- File.read(path), do: JSON.decode(content)
  end

  defp save(path, credentials) do
    directory = Path.dirname(path)
    File.mkdir_p!(directory)
    File.chmod!(directory, 0o700)
    temporary = path <> ".#{System.unique_integer([:positive])}.tmp"
    {:ok, file} = File.open(temporary, [:write, :exclusive])

    try do
      try do
        File.chmod!(temporary, 0o600)
        :ok = IO.binwrite(file, JSON.encode!(credentials))
      after
        File.close(file)
      end

      File.rename!(temporary, path)
      :ok
    after
      File.rm(temporary)
    end
  end

  defp credentials_path(server_url, environment) do
    config_home = configured_home(environment, "XDG_CONFIG_HOME", ".config")

    directory = Path.join([config_home, "tuist", "credentials"])
    host = credential_host(URI.parse(server_url).host)
    canonical = Path.join(directory, "#{host}.json")

    if File.exists?(canonical) do
      {:ok, canonical}
    else
      case File.ls(directory) do
        {:ok, files} ->
          name =
            files
            |> Enum.sort()
            |> Enum.find(fn name ->
              String.ends_with?(name, ".json") and
                credential_host(String.trim_trailing(name, ".json")) == host
            end)

          {:ok, if(name, do: Path.join(directory, name), else: canonical)}

        {:error, :enoent} ->
          if missing_credentials_directory?(directory),
            do: {:ok, canonical},
            else: {:error, "Could not inspect Tuist credentials directory"}

        {:error, reason} ->
          {:error, "Could not inspect Tuist credentials: #{:file.format_error(reason)}"}
      end
    end
  end

  defp missing_credentials_directory?(path) do
    case File.lstat(path) do
      {:error, :enoent} -> missing_credentials_directory?(Path.dirname(path))
      {:ok, %{type: :directory}} -> true
      {:ok, %{type: :symlink}} -> match?({:ok, %{type: :directory}}, File.stat(path))
      _ -> false
    end
  end

  defp credential_host(host), do: host |> String.downcase() |> String.trim_trailing(".")

  defp lock_path(server_url, environment) do
    state_home = configured_home(environment, "XDG_STATE_HOME", ".local/state")
    sanitized = String.replace("token_" <> server_url, ~r{[/ : ]}, "_")
    Path.join([state_home, "tuist", "auth-locks", "#{sanitized}.lock"])
  end

  defp configured_home(environment, name, fallback) do
    candidate = environment.("TUIST_" <> name) || environment.(name)

    if is_binary(candidate) and candidate != "" and Path.type(candidate) == :absolute do
      candidate
    else
      Path.join(System.user_home!(), fallback)
    end
  end

  defp request_error!(label, response), do: Mix.raise(request_error(label, response))

  defp request_error(label, {:ok, status, body}) do
    message =
      if is_map(body),
        do: Map.get(body, "message", "Unexpected response"),
        else: "Unexpected response"

    "#{label} failed (#{status}): #{message}"
  end

  defp request_error(label, {:error, reason}), do: "#{label} failed: #{inspect(reason)}"
end
