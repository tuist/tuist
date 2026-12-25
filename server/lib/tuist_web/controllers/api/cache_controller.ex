defmodule TuistWeb.API.CacheController do
  use OpenApiSpex.ControllerSpecs
  use TuistWeb, :controller

  alias OpenApiSpex.Schema
  alias Tuist.Accounts
  alias Tuist.Accounts.AccountToken
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.User
  alias Tuist.API.Pipeline
  alias Tuist.Authorization
  alias Tuist.Billing
  alias Tuist.Cache
  alias Tuist.CacheActionItems
  alias Tuist.CacheEndpoints
  alias Tuist.Kura
  alias Tuist.Kura.Identity
  alias Tuist.Storage
  alias TuistWeb.API.Authorization.AuthorizationPlug
  alias TuistWeb.API.Authorization.BillingPlug
  alias TuistWeb.API.Responses
  alias TuistWeb.API.Schemas
  alias TuistWeb.API.Schemas.ArtifactMultipartUploadUrl
  alias TuistWeb.API.Schemas.ArtifactUploadId
  alias TuistWeb.API.Schemas.CacheArtifactDownloadURL
  alias TuistWeb.API.Schemas.CacheCategory
  alias TuistWeb.API.Schemas.Error
  alias TuistWeb.API.StorageError
  alias TuistWeb.Authentication
  alias TuistWeb.Headers
  alias TuistWeb.RemoteIp

  plug(
    TuistWeb.Plugs.CastAndValidate,
    json_render_error_v2: true,
    render_error: TuistWeb.RenderAPIErrorPlug
  )

  plug TuistWeb.Plugs.LoaderPlug when action not in [:access, :endpoint, :endpoints, :token]

  plug AuthorizationPlug,
       [category: :cache]
       when action not in [:access, :endpoint, :endpoints, :token, :clean]

  plug AuthorizationPlug, [category: :cache, action: :clean] when action == :clean

  plug BillingPlug when action not in [:access, :endpoint, :endpoints, :token]

  plug :sign

  plug :validate_object_key_components
       when action in [:download, :exists, :multipart_start, :multipart_generate_url, :multipart_complete]

  tags(["Cache"])

  operation(:endpoint,
    summary: "Get the main self-hosted cache endpoint.",
    description:
      "Returns one server-configured cache URL, or null when none is configured. The first configured URL is the main endpoint. This operation never records demand or provisions capacity. Tuist-hosted clients derive their stable hostname locally and do not call this operation.",
    operation_id: "getCacheEndpoint",
    responses: %{
      ok: %OpenApiSpex.Response{
        description: "Main cache endpoint",
        headers: %{
          "cache-control" => %OpenApiSpex.Header{
            description: "How long the endpoint configuration can be cached.",
            schema: %Schema{type: :string}
          }
        },
        content: %{
          "application/json" => %OpenApiSpex.MediaType{
            schema: %Schema{
              title: "CacheEndpoint",
              type: :object,
              required: [:endpoint],
              properties: %{endpoint: %Schema{type: :string, nullable: true}}
            }
          }
        }
      }
    }
  )

  def endpoint(conn, _params) do
    endpoint = CacheEndpoints.primary_endpoint_url()
    max_age = if endpoint, do: 60, else: 5

    conn
    |> put_resp_header("cache-control", "private, max-age=#{max_age}")
    |> json(%{endpoint: endpoint})
  end

  operation(:endpoints,
    summary: "Get cache endpoints.",
    description:
      "Deprecated for new clients. Hosted clients derive stable cache URLs locally. Self-hosted clients use GET /api/cache/endpoint to discover their main cache URL. This route retains legacy endpoint selection and provisioning behavior.",
    deprecated: true,
    operation_id: "getCacheEndpoints",
    parameters: [
      {:account_handle,
       [
         in: :query,
         type: :string,
         required: false,
         description: "The name of the account to get custom cache endpoints for."
       ]}
    ],
    responses: %{
      ok: %OpenApiSpex.Response{
        description: "List of cache endpoints",
        headers: %{
          "cache-control" => %OpenApiSpex.Header{
            description:
              "How long the endpoint list stays good for. Long-lived while a dedicated instance is serving, seconds while one is being provisioned back, so a client does not hold a stand-in answer past the point it stops being right. Clients that wait for the instance get `no-cache` in that state, so each poll reaches the server.",
            schema: %Schema{type: :string}
          }
        },
        content: %{
          "application/json" => %OpenApiSpex.MediaType{
            schema: %Schema{
              title: "CacheEndpoints",
              description: "List of available cache endpoints",
              type: :object,
              required: [:endpoints],
              properties: %{
                endpoints: %Schema{
                  type: :array,
                  items: %Schema{type: :string}
                },
                provisioning: %Schema{
                  type: :boolean,
                  description:
                    "Whether a dedicated cache instance is being prepared for the account. While it is, the endpoint list can be empty, and clients should use their local cache until it is ready."
                }
              }
            }
          }
        }
      },
      forbidden: {"Not authorized to perform this action", "application/json", Error}
    }
  )

  # Freshness rather than a body field: how long an endpoint answer stays good
  # for is exactly what `Cache-Control` is for, and putting it on the server
  # means the interval is set by the side that knows whether an instance is
  # minutes away or already serving.
  # An instance placement is leaving keeps serving for at least this long after
  # its endpoint is unpublished, so an answer held for its full life is never
  # pointing at something already gone. `Tuist.Kura.placement_drain_seconds/0`
  # is what guarantees it.
  @provisioning_cache_max_age 5

  # The first CLI and Gradle plugin versions that no longer send the `kura` client
  # feature flag. They are always routed to Kura, and never to the legacy cache
  # nodes. A CLI built from source reports `x.y.z`.
  @kura_minimum_cli_version Version.parse!("4.209.0-canary.23")
  @kura_minimum_gradle_plugin_version Version.parse!("0.15.0")

  # The first CLI version that falls back to the local cache when this endpoint
  # refuses the account, rather than failing the cache proxy or `tuist bazel
  # setup`. Earlier versions get an empty endpoint list instead.
  @forbidden_minimum_cli_version Version.parse!("4.211.0")

  # Answers where the cache is, not whether the caller may use it. Clients hold
  # the answer for up to an hour, so a plan that lapses inside that window would
  # never be reported here; the refusal belongs on the token exchange, and
  # finally on the cache node itself.
  #
  # Membership is the exception: a caller that cannot read the account's cache
  # at all is refused, so the client can say which account it is logged in as.
  def endpoints(conn, params) do
    technology = technology(conn)
    account_handle = params[:account_handle]
    authorized_account_handle = authorized_account_handle(account_handle, conn)

    if is_binary(account_handle) and is_nil(authorized_account_handle) and handles_forbidden_endpoints?(conn) do
      conn
      |> put_status(:forbidden)
      |> json(%{message: forbidden_endpoints_message(conn, account_handle)})
    else
      render_endpoints(conn, authorized_account_handle, technology)
    end
  end

  defp render_endpoints(conn, account_handle, technology) do
    %{endpoints: endpoints, provisioning: provisioning} =
      Accounts.get_cache_resolution_for_handle(account_handle, technology, RemoteIp.attributed_origin(conn))

    # `no-cache` while provisioning: `:kura` clients poll this endpoint until the
    # instance serves, and an HTTP cache honoring the max-age would answer every
    # poll with the same empty list.
    cache_control =
      cond do
        provisioning and technology == :kura -> "private, no-cache, max-age=#{@provisioning_cache_max_age}"
        provisioning -> "private, max-age=#{@provisioning_cache_max_age}"
        true -> "private, max-age=#{Kura.endpoint_freshness_seconds()}"
      end

    conn
    |> put_resp_header("cache-control", cache_control)
    |> json(%{endpoints: Enum.reject(endpoints, &is_nil/1), provisioning: provisioning})
  end

  defp technology(conn) do
    cond do
      kura_client?(conn) -> :kura
      Headers.get_client_feature_flag(conn, "kura") -> :kura_with_legacy_fallback
      true -> :legacy
    end
  end

  defp kura_client?(conn) do
    cond do
      Headers.get_cli_version_string(conn) == "x.y.z" ->
        true

      cli_version = Headers.get_cli_version(conn) ->
        Version.compare(cli_version, @kura_minimum_cli_version) != :lt

      gradle_plugin_version = Headers.get_gradle_plugin_version(conn) ->
        Version.compare(gradle_plugin_version, @kura_minimum_gradle_plugin_version) != :lt

      true ->
        false
    end
  end

  defp handles_forbidden_endpoints?(conn) do
    cond do
      Headers.get_cli_version_string(conn) == "x.y.z" -> true
      cli_version = Headers.get_cli_version(conn) -> Version.compare(cli_version, @forbidden_minimum_cli_version) != :lt
      true -> false
    end
  end

  defp forbidden_endpoints_message(conn, account_handle) do
    case Authentication.authenticated_subject(conn) do
      %User{} = user ->
        user_account_name = Accounts.get_account_from_user(user).name

        "You are logged in as '#{user_account_name}', which is not a member of '#{account_handle}', so you can't access its remote cache. Log in with an account that has access to '#{account_handle}', or ask one of its admins to invite you."

      _ ->
        "The credentials in use cannot access the remote cache of '#{account_handle}'."
    end
  end

  defp free_tier_exhausted_account(nil), do: nil

  defp free_tier_exhausted_account(account_handle) do
    account = Accounts.get_account_by_handle(account_handle)

    if not is_nil(account) and Billing.cache_access_blocked?(account), do: account
  end

  defp render_free_tier_exhausted(conn, account) do
    message =
      if Billing.payment_failed?(account) do
        BillingPlug.payment_failed_message(account.name)
      else
        "The account '#{account.name}' has reached the limits of the plan 'Tuist Air' and requires upgrading to the plan 'Tuist Pro'. You can upgrade your plan at #{url(~p"/#{account.name}/billing/upgrade")}."
      end

    conn
    |> put_status(:payment_required)
    |> json(%{message: message})
  end

  defp authorized_account_handle(nil, _conn), do: nil

  defp authorized_account_handle(account_handle, conn) do
    account = Identity.account_for_handle(account_handle)
    subject = Authentication.authenticated_subject(conn)

    if not is_nil(account) and Authorization.authorize(:account_cache_endpoint_read, subject, account) == :ok do
      account.name
    end
  end

  operation(:access,
    summary: "Get first-class cache access scopes.",
    description: "Returns the authenticated subject's account-scoped and project-scoped cache access handles.",
    operation_id: "getCacheAccess",
    responses: %{
      ok:
        {"Cache access handles", "application/json",
         %Schema{
           title: "CacheAccess",
           description: "Account-scoped and project-scoped cache access handles",
           type: :object,
           required: [:accounts, :projects, :payment_required],
           properties: %{
             accounts: %Schema{
               type: :array,
               items: %Schema{type: :string}
             },
             projects: %Schema{
               type: :array,
               description:
                 "Project handles whose cache the subject may read. Carries no action; cache_grants says which projects may also be written.",
               items: %Schema{type: :string}
             },
             cache_grants: %Schema{
               type: :object,
               description:
                 "Handles by scope and action, as `{account|project: {read|write: [handle]}}`. Write implies read. Cache nodes authorize from these when present.",
               properties: %{
                 account: %Schema{
                   type: :object,
                   properties: %{
                     read: %Schema{type: :array, items: %Schema{type: :string}},
                     write: %Schema{type: :array, items: %Schema{type: :string}}
                   }
                 },
                 project: %Schema{
                   type: :object,
                   properties: %{
                     read: %Schema{type: :array, items: %Schema{type: :string}},
                     write: %Schema{type: :array, items: %Schema{type: :string}}
                   }
                 }
               }
             },
             payment_required: %Schema{
               type: :array,
               description:
                 "Account handles the subject reaches whose free tier is exhausted. Absent from the grants above, and named here so a cache node can tell an exhausted plan from a lack of access.",
               items: %Schema{type: :string}
             },
             payment_failed: %Schema{
               type: :array,
               description:
                 "The subset of payment_required whose paid plan lapsed because a subscription payment failed, so a cache node can tell the caller to settle the payment rather than to upgrade.",
               items: %Schema{type: :string}
             }
           }
         }},
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error}
    }
  )

  def access(conn, _params) do
    conn
    |> Authentication.authenticated_subject()
    |> Cache.accessible_handles()
    |> then(&json(conn, &1))
  end

  operation(:token,
    summary: "Exchange the current credential for a cache token.",
    description: """
    Returns a short-lived token that carries the authenticated subject's cache grants.

    Cache nodes verify it themselves and authorize from the grants it carries, so
    clients holding a credential a cache node cannot verify locally (a CI project
    token, for example) avoid a server round-trip per cache authorization. Exchange
    it once and reuse it until it expires. It is only accepted by cache nodes; it is
    not an API credential.
    """,
    operation_id: "getCacheToken",
    parameters: [
      {:full_handle,
       [
         in: :query,
         type: :string,
         required: false,
         description:
           "Narrows the token to one project, as `account/project`. Account-wide credentials should send this: without it the token carries every project the credential reaches, which outgrows a request header on a large account."
       ]}
    ],
    responses: %{
      ok:
        {"A cache token for the authenticated subject", "application/json",
         %Schema{
           title: "CacheToken",
           description: "A short-lived token that proves the subject's cache access",
           type: :object,
           required: [:token, :expires_in],
           properties: %{
             token: %Schema{type: :string, description: "The token to send to cache nodes."},
             expires_in: %Schema{
               type: :integer,
               description: "Seconds until the token expires."
             },
             writable: %Schema{
               type: :boolean,
               description:
                 "Whether the token may write to the project in `full_handle`. Present only when `full_handle` is sent."
             }
           }
         }},
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The credential has no cache access", "application/json", Error},
      payment_required: {"The account has exhausted its plan's free tier", "application/json", Error}
    }
  )

  def token(conn, params) do
    # Authorized before its billing status is revealed: `full_handle` is
    # caller-controlled, so answering 402 for an account the subject cannot
    # reach would let anyone probe which accounts are over the free tier.
    case params[:full_handle]
         |> scope_account_handle()
         |> authorized_account_handle(conn)
         |> free_tier_exhausted_account() do
      nil ->
        subject = Authentication.authenticated_subject(conn)
        ttl = cache_token_ttl(subject, conn.assigns[:credential_expires_at])

        {:ok, token, claims} =
          Cache.issue_cache_token(subject, scope: params[:full_handle], origin: RemoteIp.origin(conn), ttl: ttl)

        if grants_nothing?(claims, params[:full_handle]) do
          conn
          |> put_status(:forbidden)
          |> json(%{message: no_cache_access_message(subject, params[:full_handle])})
        else
          json(
            conn,
            Map.merge(
              %{token: token, expires_in: ttl},
              writable(params[:full_handle], claims)
            )
          )
        end

      account ->
        render_free_tier_exhausted(conn, account)
    end
  end

  # A token without grants only fails later, on the cache node, which can't say
  # what the credential lacks. An unscoped token whose accounts are all over the
  # free tier is still minted: it carries the billing refusal nodes answer with.
  defp grants_nothing?(%{"cache_grants" => grants} = claims, full_handle) do
    no_grants? =
      Enum.all?(grants, fn {_kind, bucket} -> bucket["read"] == [] and bucket["write"] == [] end)

    no_grants? and (scoped?(full_handle) or claims["cache_payment_required"] == [])
  end

  # Answers the same for a project the credential can't reach and one that
  # doesn't exist, because `full_handle` is caller-controlled.
  defp no_cache_access_message(subject, full_handle) do
    cond do
      lacks_project_cache_scopes?(subject) ->
        "The token in use has no access to the project cache. It needs the scopes 'project:cache:read' and 'project:cache:write', or the 'ci' scope. Create a token with those scopes and try again."

      scoped?(full_handle) ->
        "The credentials in use can't access the cache of '#{full_handle}', or the project doesn't exist."

      true ->
        "The credentials in use can't access any cache."
    end
  end

  defp lacks_project_cache_scopes?(%AuthenticatedAccount{scopes: scopes}) do
    expanded = AccountToken.expand_scopes(scopes)
    "project:cache:read" not in expanded and "project:cache:write" not in expanded
  end

  defp lacks_project_cache_scopes?(_subject), do: false

  defp scoped?(full_handle), do: is_binary(full_handle) and String.trim(full_handle) != ""

  # A cache token minted with an account token that cannot be refreshed, such
  # as one exchanged for a workload identity or a sandbox command (five
  # minutes for a repository Mac's boot), ends with it instead of buying half
  # an hour of cache access. Credentials that refresh every few minutes (a
  # user's session, a token a user granted, `issued_by`, or an agent
  # registration's) keep the full lifetime.
  # The floor stays above the 60 seconds before expiry at which the CLI, the
  # Gradle plugin and Bazel's credential helper exchange again, so a token
  # minted near its credential's end is not stale on arrival.
  @min_capped_cache_token_ttl_seconds 120

  defp cache_token_ttl(%AuthenticatedAccount{issued_by: nil, agent_registration_id: nil}, expires_at)
       when is_integer(expires_at),
       do:
         expires_at
         |> Kernel.-(System.system_time(:second))
         |> max(@min_capped_cache_token_ttl_seconds)
         |> min(Cache.cache_token_ttl_seconds())

  defp cache_token_ttl(_subject, _expires_at), do: Cache.cache_token_ttl_seconds()

  # Clients skip uploads the token cannot make. Only a project-scoped token
  # answers for a single project.
  defp writable(full_handle, %{"cache_grants" => %{"project" => %{"write" => write}}})
       when is_binary(full_handle) and full_handle != "", do: %{writable: write != []}

  defp writable(_full_handle, _claims), do: %{}

  defp scope_account_handle(nil), do: nil

  defp scope_account_handle(full_handle) do
    case String.split(full_handle, "/") do
      [account_handle, _project_handle] -> account_handle
      _ -> nil
    end
  end

  operation(:get_cache_action_item,
    summary: "Get a cache action item.",
    description: "This endpoint gets an item from the action cache.",
    operation_id: "getCacheActionItem",
    parameters: [
      account_handle: [
        in: :path,
        type: :string,
        required: true,
        description: "The name of the account that the project belongs to."
      ],
      project_handle: [
        in: :path,
        type: :string,
        required: true,
        description: "The name of the project the cache action item belongs to."
      ],
      hash: [
        in: :path,
        type: :string,
        required: true,
        description: "The hash that uniquely identifies an item in the action cache."
      ]
    ],
    responses: %{
      ok: {"The item exists in the action cache", "application/json", Schemas.CacheActionItem},
      not_found: {"The item doesn't exist in the actino cache", "application/json", Error},
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
      too_many_requests: Responses.authorization_throttled(),
      payment_required: {"The account has an invalid plan", "application/json", Error}
    }
  )

  def get_cache_action_item(%{assigns: %{selected_project: selected_project}} = conn, %{hash: hash} = _params) do
    cache_action_item =
      Tuist.KeyValueStore.get_or_update(
        [
          Atom.to_string(__MODULE__),
          "get_cache_action_item",
          selected_project.id,
          hash
        ],
        [
          ttl: Map.get(conn.assigns, :cache_ttl, to_timeout(minute: 1)),
          cache: Map.get(conn.assigns, :cache, :tuist),
          locking: true
        ],
        fn ->
          CacheActionItems.get_cache_action_item(%{
            project: selected_project,
            hash: hash
          })
        end
      )

    if is_nil(cache_action_item) do
      conn
      |> assign(:cache_outcome, :miss)
      |> put_status(:not_found)
      |> json(%{message: "The item doesn't exist in the cache."})
    else
      conn
      |> put_status(:ok)
      |> json(%{
        hash: cache_action_item.hash
      })
    end
  end

  operation(:download,
    summary: "Downloads an artifact from the cache.",
    description: """
    This endpoint returns a signed URL that can be used to download an artifact from the cache.

    The URL is signed from the request parameters alone, without a storage round trip, so
    this endpoint cannot report a cache miss. Use `cacheArtifactExists` to tell a hit from a
    miss, or treat a failing download as the miss signal.
    """,
    operation_id: "downloadCacheArtifact",
    parameters: [
      cache_category: [
        in: :query,
        type: CacheCategory,
        required: false,
        description: "The category of the cache. It's used to differentiate between different types of caches."
      ],
      project_id: [
        in: :query,
        type: :string,
        required: true,
        description: "The project identifier '{account_name}/{project_name}'."
      ],
      hash: [
        in: :query,
        type: :string,
        required: true,
        description: "The hash that uniquely identifies the artifact in the cache."
      ],
      name: [in: :query, type: :string, required: true, description: "The name of the artifact."]
    ],
    responses: %{
      ok:
        {"A signed download URL was generated. The URL is returned without verifying that the artifact is stored, so this status does not imply a cache hit: a hash that was never uploaded is signed just the same, and the download then fails with a 404 at the storage provider.",
         "application/json", CacheArtifactDownloadURL},
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
      too_many_requests: Responses.authorization_throttled(),
      not_found: {"The project doesn't exist", "application/json", Error},
      payment_required: {"The account has an invalid plan", "application/json", Error}
    }
  )

  def download(
        %{
          assigns: %{selected_project: selected_project},
          query_params: %{
            "hash" => hash,
            "name" => name,
            "project_id" => project_slug,
            "cache_category" => cache_category
          }
        } = conn,
        _params
      ) do
    expires_in = 3600

    item = %{
      hash: hash,
      name: name,
      project_slug: project_slug,
      cache_category: cache_category
    }

    url =
      Storage.generate_download_url(
        get_object_key(item),
        selected_project.account,
        expires_in: expires_in
      )

    expires_at = System.system_time(:second) + expires_in
    json(conn, %{status: "success", data: %{url: url, expires_at: expires_at}})
  end

  def download(conn, _params) do
    conn |> put_status(400) |> json(%{message: "The request has missing or invalid parameters"})
  end

  operation(:exists,
    summary: "It checks if an artifact exists in the cache.",
    description: """
    This endpoint checks if an artifact exists in the cache. It returns a 404 status code if the artifact does not exist.

    It is the only cache endpoint that reaches storage to answer, so it is what clients
    should use to tell a cache hit from a miss. `downloadCacheArtifact` signs a URL without
    checking storage and answers 200 either way.
    """,
    operation_id: "cacheArtifactExists",
    parameters: [
      cache_category: [
        in: :query,
        type: CacheCategory,
        required: false,
        description: "The category of the cache. It's used to differentiate between different types of caches."
      ],
      project_id: [
        in: :query,
        type: :string,
        required: true,
        description: "The project identifier '{account_name}/{project_name}'."
      ],
      hash: [
        in: :query,
        type: :string,
        required: true,
        description: "The hash that uniquely identifies the artifact in the cache."
      ],
      name: [in: :query, type: :string, required: true, description: "The name of the artifact."]
    ],
    responses: %{
      ok:
        {"The artifact exists", "application/json",
         %Schema{
           title: "CacheArtifactExistence",
           description: "The artifact exists in the cache and can be downloaded",
           type: :object,
           properties: %{
             status: %Schema{type: :string, default: "success", enum: ["success"]},
             data: %Schema{
               type: :object,
               properties: %{}
             }
           }
         }},
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
      too_many_requests: Responses.authorization_throttled(),
      not_found:
        {"The artifact doesn't exist", "application/json",
         %Schema{
           title: "AbsentCacheArtifact",
           type: :object,
           properties: %{
             errors: %Schema{
               type: :array,
               items: %Schema{
                 type: :object,
                 properties: %{
                   message: %Schema{type: :string},
                   code: %Schema{type: :string, default: "not_found"}
                 }
               }
             }
           }
         }},
      payment_required: {"The account has an invalid plan", "application/json", Error}
    }
  )

  def exists(
        %{
          assigns: %{selected_project: selected_project},
          query_params: %{
            "hash" => hash,
            "name" => name,
            "project_id" => project_slug,
            "cache_category" => cache_category
          }
        } = conn,
        _params
      ) do
    exists =
      Storage.object_exists?(
        get_object_key(%{
          hash: hash,
          name: name,
          project_slug: project_slug,
          cache_category: cache_category
        }),
        selected_project.account
      )

    if exists do
      json(conn, %{status: "success", data: %{}})
    else
      conn
      |> put_status(404)
      |> json(%{errors: [%{message: "The artifact was not found", code: "not_found"}]})
    end
  end

  def exists(conn, _params) do
    conn |> put_status(400) |> json(%{message: "The request has missing or invalid parameters"})
  end

  operation(:upload_cache_action_item,
    summary: "It uploads a given cache action item.",
    description:
      "The endpoint caches a given action item without uploading a file. To upload files, use the multipart upload instead.",
    operation_id: "uploadCacheActionItem",
    parameters: [
      account_handle: [
        in: :path,
        type: :string,
        required: true,
        description: "The name of the account that the project belongs to."
      ],
      project_handle: [
        in: :path,
        type: :string,
        required: true,
        description: "The name of the project to clean cache for"
      ]
    ],
    request_body:
      {"Cache action item upload params", "application/json",
       %Schema{
         title: "CacheActionItemUploadParams",
         type: :object,
         properties: %{
           hash: %Schema{type: :string, description: "The hash of the cache action item."}
         }
       }},
    responses: %{
      created: {"The action item was cached", "application/json", Schemas.CacheActionItem},
      ok: {"The request is valid but the cache action item already exists", "application/json", Schemas.CacheActionItem},
      bad_request: {"The request has missing or invalid parameters", "application/json", Error},
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
      too_many_requests: Responses.authorization_throttled(),
      not_found: {"The project doesn't exist", "application/json", Error},
      payment_required: {"The account has an invalid plan", "application/json", Error}
    }
  )

  def upload_cache_action_item(
        %{assigns: %{selected_project: selected_project}, body_params: %{hash: hash}} = conn,
        _params
      ) do
    :ok =
      Pipeline.async_push(
        {:create_cache_action_item,
         %{
           project_id: selected_project.id,
           hash: hash,
           inserted_at: DateTime.utc_now(:second),
           updated_at: DateTime.utc_now(:second)
         }}
      )

    conn
    |> put_status(:created)
    |> json(%{hash: hash})
  end

  operation(:multipart_start,
    summary: "It initiates a multipart upload in the cache.",
    description:
      "The endpoint returns an upload ID that can be used to generate URLs for the individual parts and complete the upload.",
    operation_id: "startCacheArtifactMultipartUpload",
    parameters: [
      cache_category: [
        in: :query,
        type: CacheCategory,
        required: false,
        description: "The category of the cache. It's used to differentiate between different types of caches."
      ],
      project_id: [
        in: :query,
        type: :string,
        required: true,
        description: "The project identifier '{account_name}/{project_name}'."
      ],
      hash: [
        in: :query,
        type: :string,
        required: true,
        description: "The hash that uniquely identifies the artifact in the cache."
      ],
      name: [in: :query, type: :string, required: true, description: "The name of the artifact."]
    ],
    responses: %{
      ok: {"The upload has been started", "application/json", ArtifactUploadId},
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
      too_many_requests: Responses.authorization_throttled(),
      not_found: {"The project doesn't exist", "application/json", Error},
      payment_required: {"The account has an invalid plan", "application/json", Error}
    }
  )

  def multipart_start(
        %{
          assigns: %{selected_project: selected_project},
          query_params: %{
            "hash" => hash,
            "name" => name,
            "project_id" => project_slug,
            "cache_category" => cache_category
          }
        } = conn,
        _params
      ) do
    object_key =
      get_object_key(%{
        hash: hash,
        name: name,
        project_slug: project_slug,
        cache_category: cache_category
      })

    case Storage.multipart_start(object_key, selected_project.account) do
      {:ok, upload_id} ->
        json(conn, %{status: "success", data: %{upload_id: upload_id}})

      {:error, _reason} ->
        StorageError.render(conn)
    end
  end

  def multipart_start(conn, _params) do
    conn |> put_status(400) |> json(%{message: "The request has missing or invalid parameters"})
  end

  operation(:multipart_generate_url,
    summary: "It generates a signed URL for uploading a part.",
    description:
      "Given an upload ID and a part number, this endpoint returns a signed URL that can be used to upload a part of a multipart upload. The URL is short-lived and expires in 120 seconds.",
    operation_id: "generateCacheArtifactMultipartUploadURL",
    parameters: [
      cache_category: [
        in: :query,
        type: CacheCategory,
        required: false,
        description: "The category of the cache. It's used to differentiate between different types of caches."
      ],
      content_length: [
        in: :query,
        type: :integer,
        required: false,
        description: "The size in bytes of the part that will be uploaded. It's used to generate the signed URL."
      ],
      project_id: [
        in: :query,
        type: :string,
        required: true,
        description: "The project identifier '{account_name}/{project_name}'."
      ],
      hash: [
        in: :query,
        type: :string,
        required: true,
        description: "The hash that uniquely identifies the artifact in the cache."
      ],
      part_number: [
        in: :query,
        type: :integer,
        required: true,
        description: "The part number of the multipart upload."
      ],
      upload_id: [
        in: :query,
        type: :string,
        required: true,
        description: "The upload ID."
      ],
      name: [in: :query, type: :string, required: true, description: "The name of the artifact."]
    ],
    responses: %{
      ok: {"The URL has been generated", "application/json", ArtifactMultipartUploadUrl},
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
      too_many_requests: Responses.authorization_throttled(),
      not_found: {"The project doesn't exist", "application/json", Error},
      payment_required: {"The account has an invalid plan", "application/json", Error}
    }
  )

  def multipart_generate_url(
        %{
          assigns: %{selected_project: selected_project},
          query_params:
            %{
              "hash" => hash,
              "name" => name,
              "project_id" => project_slug,
              "part_number" => part_number,
              "upload_id" => upload_id,
              "cache_category" => cache_category
            } = params
        } = conn,
        _params
      ) do
    expires_in = 120
    content_length = Map.get(params, "content_length")

    url =
      Storage.multipart_generate_url(
        get_object_key(%{
          hash: hash,
          name: name,
          project_slug: project_slug,
          cache_category: cache_category
        }),
        upload_id,
        part_number,
        selected_project.account,
        expires_in: expires_in,
        content_length: if(is_nil(content_length), do: nil, else: String.to_integer(content_length))
      )

    json(conn, %{status: "success", data: %{url: url}})
  end

  def multipart_generate_url(conn, _params) do
    conn |> put_status(400) |> json(%{message: "The request has missing or invalid parameters"})
  end

  operation(:multipart_complete,
    summary: "It completes a multi-part upload.",
    description:
      "Given the upload ID and all the parts with their ETags, this endpoint completes the multipart upload. The cache will then be able to serve the artifact.",
    operation_id: "completeCacheArtifactMultipartUpload",
    request_body:
      {"Multi-part upload parts", "application/json",
       %Schema{
         type: :object,
         properties: %{
           parts: %Schema{
             type: :array,
             items: %Schema{
               type: :object,
               properties: %{
                 part_number: %Schema{type: :integer, description: "The part number"},
                 etag: %Schema{type: :string, description: "The ETag of the part"}
               }
             }
           }
         }
       }},
    parameters: [
      cache_category: [
        in: :query,
        type: CacheCategory,
        required: false,
        description: "The category of the cache. It's used to differentiate between different types of caches."
      ],
      project_id: [
        in: :query,
        type: :string,
        required: true,
        description: "The project identifier '{account_name}/{project_name}'."
      ],
      hash: [
        in: :query,
        type: :string,
        required: true,
        description: "The hash that uniquely identifies the artifact in the cache."
      ],
      upload_id: [
        in: :query,
        type: :string,
        required: true,
        description: "The upload ID."
      ],
      name: [in: :query, type: :string, required: true, description: "The name of the artifact."]
    ],
    responses: %{
      ok:
        {"The upload has been completed", "application/json",
         %Schema{
           title: "CacheArtifactMultipartUploadCompletion",
           description:
             "This response confirms that the upload has been completed successfully. The cache will now be able to serve the artifact.",
           type: :object,
           properties: %{
             status: %Schema{type: :string, default: "success", enum: ["success"]},
             data: %Schema{
               type: :object,
               properties: %{}
             }
           }
         }},
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
      too_many_requests: Responses.authorization_throttled(),
      not_found: {"The project doesn't exist", "application/json", Error},
      conflict: {"The multipart upload is no longer active", "application/json", Error},
      payment_required: {"The account has an invalid plan", "application/json", Error}
    }
  )

  def multipart_complete(
        %{
          query_params: %{
            "hash" => hash,
            "name" => name,
            "project_id" => project_slug,
            "upload_id" => upload_id,
            "cache_category" => cache_category
          },
          body_params: %{parts: parts},
          assigns: %{selected_project: selected_project}
        } = conn,
        _params
      ) do
    item = %{
      hash: hash,
      name: name,
      project_slug: project_slug,
      cache_category: cache_category
    }

    case Storage.multipart_complete_upload(
           get_object_key(item),
           upload_id,
           Enum.map(parts, fn %{part_number: part_number, etag: etag} ->
             {part_number, etag}
           end),
           selected_project.account
         ) do
      :ok ->
        json(conn, %{status: "success", data: %{}})

      {:error, :multipart_upload_not_found} ->
        conn
        |> put_status(:conflict)
        |> json(%{message: "The multipart upload is no longer active. Start a new upload and retry."})

      {:error, _reason} ->
        StorageError.render(conn)
    end
  end

  def multipart_complete(conn, _params) do
    conn |> put_status(400) |> json(%{message: "The request has missing or invalid parameters"})
  end

  operation(:clean,
    summary: "Cleans cache for a given project",
    operation_id: "cleanCache",
    parameters: [
      account_handle: [
        in: :path,
        type: :string,
        required: true,
        description: "The name of the account that the project belongs to."
      ],
      project_handle: [
        in: :path,
        type: :string,
        required: true,
        description: "The name of the project to clean cache for"
      ]
    ],
    responses: %{
      no_content: "The cache has been successfully cleaned",
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
      too_many_requests: Responses.authorization_throttled(),
      not_found: {"The project was not found", "application/json", Error}
    }
  )

  def clean(%{assigns: %{selected_project: %{id: project_id}}} = conn, _params) do
    %{
      project_id: project_id
    }
    |> Tuist.Projects.Workers.CleanProjectWorker.new()
    |> Oban.insert!()

    send_resp(conn, :no_content, "")
  end

  # `hash` and `name` become segments of the object key.
  defp validate_object_key_components(conn, _opts) do
    if Enum.all?(["hash", "name"], &Storage.valid_key_segment?(conn.query_params[&1])) do
      conn
    else
      conn
      |> put_status(400)
      |> json(%{message: "The request has missing or invalid parameters"})
      |> halt()
    end
  end

  defp get_object_key(%{hash: hash, cache_category: cache_category, name: name, project_slug: project_slug}) do
    if cache_category == nil do
      "#{String.downcase(project_slug)}/#{hash}/#{name}"
    else
      "#{String.downcase(project_slug)}/#{cache_category}/#{hash}/#{name}"
    end
  end

  defp sign(%{query_params: %{"hash" => hash}} = conn, _opts), do: sign_conn(conn, hash)
  defp sign(%{path_params: %{"hash" => hash}} = conn, _opts), do: sign_conn(conn, hash)
  defp sign(conn, _opts), do: conn

  defp sign_conn(conn, hash) do
    if Tuist.Environment.test?() or Tuist.Environment.dev?() do
      put_resp_header(conn, "x-tuist-signature", "tuist")
    else
      put_resp_header(conn, "x-tuist-signature", Tuist.License.sign(hash))
    end
  end
end
