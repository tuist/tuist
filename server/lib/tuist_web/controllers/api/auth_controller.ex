defmodule TuistWeb.API.AuthController do
  use OpenApiSpex.ControllerSpecs
  use TuistWeb, :controller

  alias OpenApiSpex.Schema
  alias Tuist.Accounts
  alias Tuist.Accounts.User
  alias Tuist.Accounts.UserToken
  alias Tuist.Authentication
  alias Tuist.Authentication.RefreshReplays
  alias Tuist.Environment
  alias Tuist.OAuth.Apple
  alias TuistWeb.API.Schemas.AuthenticationTokens
  alias TuistWeb.DeviceCodeHTML
  alias TuistWeb.RemoteIp
  alias TuistWeb.WarningsHeaderPlug

  require Logger

  plug(TuistWeb.Plugs.CastAndValidate,
    json_render_error_v2: true,
    render_error: TuistWeb.RenderAPIErrorPlug
  )

  @refresh_token_ttl {4, :weeks}
  @access_token_ttl {10, :minutes}

  tags(["Authentication"])

  defmodule Error do
    @moduledoc false
    require OpenApiSpex

    OpenApiSpex.schema(%{
      type: :object,
      properties: %{
        message: %Schema{
          type: :string
        }
      }
    })
  end

  operation(:create_device_code,
    summary: "Start a device sign-in.",
    description: """
    Starts the device authorization flow (RFC 8628). Show `user_code` to the person signing in and ask them to \
    open `verification_uri` and enter it, or open `verification_uri_complete`, which pre-fills it for them to \
    check against the one you show. Then poll `getDeviceCode` with `device_code`, which is a secret, every \
    `interval` seconds until it returns tokens, for at most `expires_in` seconds.
    """,
    operation_id: "createDeviceCode",
    responses: %{
      ok:
        {"The device sign-in was started", "application/json",
         %Schema{
           title: "DeviceAuthorization",
           type: :object,
           properties: %{
             device_code: %Schema{type: :string, description: "The secret code to poll for tokens with."},
             user_code: %Schema{type: :string, description: "The short code the person enters in the browser."},
             verification_uri: %Schema{type: :string, description: "The page where the person enters the code."},
             verification_uri_complete: %Schema{
               type: :string,
               description:
                 "The same page with the code filled in. The person still confirms it matches the one shown to them."
             },
             expires_in: %Schema{type: :integer, description: "Seconds until the codes expire."},
             interval: %Schema{type: :integer, description: "Seconds to wait between polls."}
           },
           required: [:device_code, :user_code, :verification_uri, :expires_in, :interval]
         }}
    }
  )

  def create_device_code(conn, _params) do
    {:ok, device_code} =
      Accounts.create_device_authorization(%{
        ip: RemoteIp.get(conn),
        user_agent: conn |> get_req_header("user-agent") |> List.first()
      })

    user_code = Accounts.format_user_code(device_code.user_code)

    json(conn, %{
      device_code: device_code.code,
      user_code: user_code,
      verification_uri: url(~p"/auth/device"),
      verification_uri_complete: url(~p"/auth/device?#{%{code: user_code}}"),
      expires_in: Accounts.device_code_ttl_seconds(),
      interval: 1
    })
  end

  operation(:device_code,
    summary: "Get a specific device code.",
    description: "This endpoint returns a token for a given device code if the device code is authenticated.",
    operation_id: "getDeviceCode",
    parameters: [
      device_code: [
        in: :path,
        type: :string,
        required: true,
        description: "The device code to query."
      ]
    ],
    responses: %{
      ok:
        {"The device code is authenticated", "application/json",
         %Schema{
           title: "DeviceCodeAuthenticationTokens",
           description: "Token to authenticate the user with.",
           type: :object,
           properties: %{
             token: %Schema{
               type: :string,
               description: "User authentication token",
               deprecated: true
             },
             access_token: %Schema{
               type: :string,
               description: "A short-lived token to authenticate API requests as user."
             },
             refresh_token: %Schema{
               type: :string,
               description: "A token to generate new access tokens when they expire."
             }
           }
         }},
      accepted: {"The device code is not authenticated", "application/json", %Schema{type: :object}},
      bad_request: {"The request was not accepted, e.g., when the device code is expired", "application/json", Error}
    }
  )

  def device_code(%{path_params: %{"device_code" => device_code_string}} = conn, _params) do
    device_code = Accounts.get_device_code(device_code_string)

    cond do
      is_nil(device_code) ->
        conn
        |> put_status(:accepted)
        |> json(%{})

      Accounts.device_code_expired?(device_code) ->
        conn
        |> put_status(:bad_request)
        |> json(%{message: "The device code has expired."})

      !device_code.authenticated ->
        conn
        |> put_status(:accepted)
        |> json(%{})

      link_code_polled_elsewhere?(conn, device_code) ->
        Logger.warning(
          "Device code poll refused: user_id=#{device_code.user_id} device_code_id=#{device_code.id} " <>
            "approver_ip=#{device_code.requester_ip} poller_ip=#{RemoteIp.get(conn)}"
        )

        conn
        |> put_link_sign_in_deprecation(device_code)
        |> put_status(:bad_request)
        |> json(%{
          message:
            "This sign-in was approved on a different network than the one finishing it. Update Tuist to its latest version and sign in again."
        })

      Accounts.device_code_used?(device_code) ->
        device_code_already_used(conn)

      true ->
        conn
        |> put_link_sign_in_deprecation(device_code)
        |> issue_device_code_tokens(device_code)
    end
  end

  # Codes without a user code come from the link flow, which old clients
  # (CLI 4.216 and earlier) open with a code they chose. Anyone who sent the
  # link can poll that code too, so only the approving browser's network gets
  # the tokens. The flow is retired once those clients leave the documented
  # support window (https://docs.tuist.dev/en/cli/compatibility).
  defp link_code_polled_elsewhere?(conn, device_code) do
    is_nil(device_code.user_code) and device_code.requester_ip != RemoteIp.get(conn)
  end

  defp put_link_sign_in_deprecation(conn, %{user_code: nil}) do
    WarningsHeaderPlug.put_warning(
      conn,
      "This version of Tuist signs in through a link that stops working on #{DeviceCodeHTML.link_sign_in_end_date()}. Update Tuist to keep signing in through the browser."
    )
  end

  defp put_link_sign_in_deprecation(conn, _device_code), do: conn

  # Consuming the code first means only one poll receives the tokens. A later
  # or losing concurrent poll gets a 400, which ends the CLI's polling with a
  # message instead of waiting forever. The code is consumed and the tokens
  # signed under the account's credential lock, so a mailbox proof that
  # revokes the approval either lands first, deleting the code, or after,
  # revoking the tokens.
  defp issue_device_code_tokens(conn, device_code) do
    user = Accounts.get_user!(device_code.user_id, preload: [:account])

    with_token_identity(conn, user, fn user ->
      # Refreshing carries the claims over, so the tokens keep the SSO
      # sign-in that approved the code for `ensure_refresh_satisfies_sso/1`.
      claims =
        %{"email" => user.email, "preferred_username" => user.username}
        |> Map.merge(UserToken.sso_claims(device_code))
        |> Map.merge(Authentication.origin_claims(RemoteIp.origin(conn)))

      case Accounts.issue_user_credential(user, fn -> consume_and_sign(device_code, user, claims) end) do
        {:ok, tokens} ->
          # With the approval's log line, says where a device sign-in's tokens went.
          Logger.info(
            "Device code tokens issued: user_id=#{user.id} device_code_id=#{device_code.id} " <>
              "requester_ip=#{device_code.requester_ip} poller_ip=#{RemoteIp.get(conn)}"
          )

          conn
          |> put_status(:ok)
          |> json(tokens)

        {:error, reason} when reason in [:already_used, :credentials_revoked] ->
          device_code_already_used(conn)
      end
    end)
  end

  defp consume_and_sign(device_code, user, claims) do
    with {:ok, _device_code} <- Accounts.consume_device_code(device_code) do
      {:ok, access_token, _opts} =
        Authentication.encode_and_sign(user, claims, token_type: :access, ttl: @access_token_ttl)

      {:ok, refresh_token, _opts} =
        Authentication.encode_and_sign(user, claims, token_type: :refresh, ttl: @refresh_token_ttl)

      {:ok, %{access_token: access_token, refresh_token: refresh_token}}
    end
  end

  defp device_code_already_used(conn) do
    conn
    |> put_status(:bad_request)
    |> json(%{message: "The device code was already used. Sign in again."})
  end

  operation(:refresh_token,
    summary: "Request new tokens.",
    description: "This endpoint returns new tokens for a given refresh token if the refresh token is valid.",
    operation_id: "refreshToken",
    request_body:
      {"Token params", "application/json",
       %Schema{
         type: :object,
         properties: %{
           refresh_token: %Schema{
             type: :string,
             description: "User refresh token"
           }
         },
         required: [:refresh_token]
       }, required: true},
    responses: %{
      ok: {
        "Succcessfully generated new API tokens.",
        "application/json",
        AuthenticationTokens
      },
      unauthorized: {"You need to be authenticated to issue new tokens", "application/json", Error},
      bad_request: {"The token can't be refreshed because it has invalid type", "application/json", Error}
    }
  )

  def refresh_token(%{body_params: %{refresh_token: refresh_token}} = conn, _params) do
    case RefreshReplays.exchange("api", refresh_token, fn -> refresh_tokens(conn, refresh_token) end) do
      {:ok, tokens} ->
        conn
        |> put_status(:ok)
        |> json(tokens)

      {:error, :invalid_refresh_token} ->
        conn
        |> put_status(:unauthorized)
        |> json(%{message: "The refresh token is expired or invalid"})

      {:error, :access_token_exchange_failed} ->
        conn
        |> put_status(:unauthorized)
        |> json(%{
          message: "The refresh token is invalid."
        })

      # 401, which existing clients answer by signing out, so the user signs
      # in again through the browser, where the organization's SSO applies.
      {:error, :sso_required} ->
        conn
        |> put_status(:unauthorized)
        |> json(%{
          message:
            "Your organization requires single sign-on. Run `tuist auth login` to sign in through your identity provider."
        })
    end
  end

  # A refresh token acts for the user in every account, as the sign-in that
  # issued it did, so it is renewed only while its SSO claims (or the user's
  # linked identities, or the grace period) still satisfy the user's
  # SSO-enforcing organizations. See `Accounts.refresh_sso_claims/2`. A user's
  # token is rotated while the account is locked against a mailbox proof
  # revoking it, and `Authentication.refresh/2` verifies it again under that
  # lock, so a token revoked meanwhile is refused. Tokens that don't decode to
  # a user are left to `Authentication.refresh/2` to handle as before.
  defp refresh_tokens(conn, refresh_token) do
    case Tuist.Guardian.resource_from_token(refresh_token, %{"typ" => "refresh"}) do
      {:ok, %User{} = user, claims} ->
        case Accounts.issue_user_credential(user, fn -> refresh_user_tokens(conn, refresh_token, user, claims) end) do
          {:error, :credentials_revoked} -> {:error, :invalid_refresh_token}
          result -> result
        end

      _ ->
        rotate_refresh_token(conn, refresh_token, nil)
    end
  end

  defp refresh_user_tokens(conn, refresh_token, user, claims) do
    with {:ok, sso_claims} <- Accounts.refresh_sso_claims(user, claims) do
      rotate_refresh_token(conn, refresh_token, sso_claims)
    end
  end

  defp rotate_refresh_token(conn, refresh_token, sso_claims) do
    case Authentication.refresh(refresh_token,
           ttl: @refresh_token_ttl,
           sso_claims: sso_claims,
           origin: RemoteIp.origin(conn)
         ) do
      {:error, _} ->
        {:error, :invalid_refresh_token}

      {:ok, {_old_token, _old_claims}, {new_refresh_token, _new_claims}} ->
        case Authentication.exchange(new_refresh_token, "refresh", "access", ttl: @access_token_ttl) do
          {:ok, _old_token_with_claims, {new_access_token, _new_access_token_claims}} ->
            {:ok, %{access_token: new_access_token, refresh_token: new_refresh_token}}

          {:error, reason} ->
            Tuist.Analytics.authentication_token_refresh_error(%{
              reason: if(is_binary(reason), do: reason, else: Atom.to_string(reason)),
              cli_version: TuistWeb.Headers.get_cli_version_string(conn)
            })

            {:error, :access_token_exchange_failed}
        end
    end
  end

  operation(:authenticate,
    summary: "Authenticate with email and password.",
    description: "This endpoint returns API tokens for a given email and password.",
    operation_id: "authenticate",
    request_body:
      {"Authentication params.", "application/json",
       %Schema{
         type: :object,
         properties: %{
           email: %Schema{
             type: :string,
             description: "The email to authenticate with."
           },
           password: %Schema{
             type: :string,
             description: "The password to authenticate with."
           }
         },
         required: [:email, :password]
       }, required: true},
    responses: %{
      ok: {
        "Successfully authenticated and returned new API tokens.",
        "application/json",
        AuthenticationTokens
      },
      unauthorized: {"Invalid email or password.", "application/json", Error},
      too_many_requests: {"You've exceeded the rate limit.", "application/json", Error}
    }
  )

  operation(:authenticate_apple,
    summary: "Authenticate with Apple identity token.",
    description:
      "This endpoint returns API tokens for a given Apple identity token and authorization code from the first-party Tuist iOS app.",
    operation_id: "authenticateApple",
    request_body:
      {"Apple authentication params.", "application/json",
       %Schema{
         type: :object,
         properties: %{
           identity_token: %Schema{
             type: :string,
             description: "The Apple identity token."
           },
           authorization_code: %Schema{
             type: :string,
             description: "The Apple authorization code."
           }
         },
         required: [:identity_token, :authorization_code]
       }, required: true},
    responses: %{
      ok: {
        "Successfully authenticated and returned new API tokens.",
        "application/json",
        AuthenticationTokens
      },
      unauthorized: {"Invalid Apple identity token or authorization code.", "application/json", Error},
      bad_request: {"Invalid request parameters.", "application/json", Error}
    }
  )

  def authenticate(conn, params) do
    case TuistWeb.RateLimit.Auth.hit(conn) do
      {:allow, _count} ->
        do_authenticate(conn, params)

      {:deny, _limit} ->
        conn
        |> put_status(:too_many_requests)
        |> json(%{message: "You've exceeded the rate limit. Try again later."})
    end
  end

  def do_authenticate(%{body_params: %{email: email, password: password}} = conn, _params) do
    if Environment.email_auth_enabled?() do
      authenticate_with_password(conn, email, password)
    else
      conn
      |> put_status(:forbidden)
      |> json(%{message: "Email and password sign-in is disabled."})
    end
  end

  defp authenticate_with_password(conn, email, password) do
    result = Accounts.get_user_by_email_and_password(email, password)

    # Same record as the browser sign-in, so a username spray split across
    # the CLI and the web form is counted together per client_address.
    Logger.info("authentication attempt",
      auth_outcome: password_outcome(result),
      auth_principal: Tuist.ThreatIndicators.principal(email),
      # This pipeline has no observability context, so attach the source here.
      client_address: conn |> RemoteIp.get() |> Tuist.ThreatIndicators.client_address()
    )

    case result do
      {:error, :not_confirmed} ->
        conn
        |> put_status(:unauthorized)
        |> json(%{message: "Please confirm your account before logging in."})

      {:error, :invalid_email_or_password} ->
        conn
        |> put_status(:unauthorized)
        |> json(%{message: "Invalid email or password."})

      {:ok, user} ->
        issue_user_tokens(conn, user)
    end
  end

  defp password_outcome({:ok, _user}), do: "success"
  defp password_outcome({:error, :not_confirmed}), do: "unconfirmed"
  defp password_outcome({:error, _reason}), do: "invalid_credentials"

  defp with_token_identity(conn, user, issue) do
    case Accounts.token_identity(user) do
      {:ok, user} -> issue.(user)
      {:error, :invalid_grant} -> conn |> put_status(:unauthorized) |> json(%{message: "User identity is incomplete."})
    end
  end

  defp issue_user_tokens(conn, user) do
    # Direct credential endpoints cannot silently skip an enrolled factor.
    # CLI/device login completes the browser challenge before authorization.
    # Tokens also act for the user in every account, so members of an
    # organization that enforces single sign-on have to sign in through its
    # provider in the browser.
    cond do
      Accounts.UserMFA.enabled?(user) ->
        conn
        |> put_status(:unauthorized)
        |> json(%{message: "Two-factor authentication is enabled. Use browser sign-in."})

      # 401 like the MFA refusal above, whose message released clients show.
      Accounts.sso_requirement(user, nil) != :ok ->
        conn
        |> put_status(:unauthorized)
        |> json(%{message: "Your organization requires single sign-on. Sign in through your identity provider instead."})

      # A password exchange proves no second factor, so it can't satisfy an
      # organization that requires one.
      Accounts.mfa_requirement(user, nil) != :ok ->
        conn
        |> put_status(:unauthorized)
        |> json(%{message: "Your organization requires two-factor authentication. Use browser sign-in."})

      true ->
        with_token_identity(conn, user, fn user ->
          claims =
            Map.merge(
              %{"email" => user.email, "preferred_username" => user.username},
              Authentication.origin_claims(RemoteIp.origin(conn))
            )

          {:ok, access_token, _opts} =
            Authentication.encode_and_sign(
              user,
              claims,
              token_type: :access,
              ttl: @access_token_ttl
            )

          {:ok, refresh_token, _opts} =
            Authentication.encode_and_sign(
              user,
              claims,
              token_type: :refresh,
              ttl: @refresh_token_ttl
            )

          conn
          |> put_status(:ok)
          |> json(%{
            access_token: access_token,
            refresh_token: refresh_token
          })
        end)
    end
  end

  def authenticate_apple(
        %{body_params: %{identity_token: identity_token, authorization_code: authorization_code}} = conn,
        _params
      ) do
    case Apple.verify_apple_identity_token_and_create_user(identity_token, authorization_code) do
      {:ok, user} ->
        issue_user_tokens(conn, user)

      {:error, reason} ->
        conn
        |> put_status(:unauthorized)
        |> json(%{message: "Apple authentication failed: #{reason}"})
    end
  end
end
