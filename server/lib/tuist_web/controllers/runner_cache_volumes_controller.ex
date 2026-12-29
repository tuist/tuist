defmodule TuistWeb.RunnerCacheVolumesController do
  use TuistWeb, :controller

  alias Tuist.Environment
  alias Tuist.Kubernetes.Client, as: K8sClient
  alias Tuist.Runners.ActionsCache
  alias Tuist.Runners.CacheVolumes
  alias Tuist.Runners.ExecutionTokens
  alias Tuist.Runners.VolumePrefetch

  @node_name_extra "authentication.kubernetes.io/node-name"

  def authorize(conn, params) do
    with :ok <- authenticate(conn, params),
         {:ok, identity} <- CacheVolumes.allocate(params) do
      conn |> put_resp_header("cache-control", "no-store") |> json(identity)
    else
      {:error, :pending} ->
        conn
        |> put_resp_header("cache-control", "no-store")
        |> put_resp_header("retry-after", "1")
        |> put_status(425)
        |> json(%{error: "job execution pending"})

      # The capacity chosen for the job's copy exceeds what the host holds.
      {:error, :capacity} ->
        conn
        |> put_resp_header("cache-control", "no-store")
        |> put_status(507)
        |> json(%{error: "capacity"})

      _ ->
        conn |> put_status(:forbidden) |> json(%{error: "cache volume unavailable"})
    end
  end

  def checkout(conn, params) do
    with :ok <- authenticate(conn, params),
         {:ok, checkout} <- CacheVolumes.allocate_checkout(params) do
      conn |> put_resp_header("cache-control", "no-store") |> json(checkout)
    else
      {:error, :pending} ->
        conn
        |> put_resp_header("cache-control", "no-store")
        |> put_resp_header("retry-after", "1")
        |> put_status(425)
        |> json(%{error: "job execution pending"})

      _ ->
        conn |> put_status(:forbidden) |> json(%{error: "checkout unavailable"})
    end
  end

  def docker(conn, params) do
    with :ok <- authenticate(conn, params),
         {:ok, identity} <- CacheVolumes.allocate_docker(params) do
      conn |> put_resp_header("cache-control", "no-store") |> json(identity)
    else
      {:error, :pending} ->
        conn
        |> put_resp_header("cache-control", "no-store")
        |> put_resp_header("retry-after", "1")
        |> put_status(425)
        |> json(%{error: "job execution pending"})

      # No job of the repository was seen using Docker yet.
      {:error, :unseen} ->
        conn |> put_resp_header("cache-control", "no-store") |> put_status(:not_found) |> json(%{error: "unseen"})

      _ ->
        conn |> put_status(:forbidden) |> json(%{error: "docker cache unavailable"})
    end
  end

  # The BuildKit state of the account whose Dockerfile build the pod runs.
  def image_build(conn, params) do
    with :ok <- authenticate(conn, params),
         {:ok, identity} <- CacheVolumes.allocate_image_build(params) do
      conn |> put_resp_header("cache-control", "no-store") |> json(identity)
    else
      {:error, :capacity} ->
        conn |> put_resp_header("cache-control", "no-store") |> put_status(507) |> json(%{error: "capacity"})

      _ ->
        conn |> put_status(:forbidden) |> json(%{error: "buildkit cache unavailable"})
    end
  end

  # The cache-signing grant for the job the pod actually executes, asked by the
  # node agent for the job-started hook. 404: the job gets none (a fork's).
  def grant(conn, params) do
    with :ok <- authenticate(conn, params),
         {:ok, grant} <- CacheVolumes.cache_grant(params) do
      conn |> put_resp_header("cache-control", "no-store") |> json(%{cache_signing_grant: grant})
    else
      {:error, :pending} ->
        conn
        |> put_resp_header("cache-control", "no-store")
        |> put_resp_header("retry-after", "1")
        |> put_status(425)
        |> json(%{error: "job execution pending"})

      {:error, :untrusted} ->
        conn |> put_resp_header("cache-control", "no-store") |> put_status(:not_found) |> json(%{error: "no grant"})

      _ ->
        conn |> put_status(:forbidden) |> json(%{error: "cache grant unavailable"})
    end
  end

  # A job's GitHub Actions OIDC token, forwarded by the node agent from the
  # job-started hook, binding the pod's session to the job it names.
  def execution(conn, params) do
    with :ok <- authenticate(conn, params),
         :ok <- ExecutionTokens.prove(params) do
      conn |> put_resp_header("cache-control", "no-store") |> json(%{})
    else
      _ -> conn |> put_status(:forbidden) |> json(%{error: "execution token rejected"})
    end
  end

  def docker_seen(conn, params) do
    with :ok <- authenticate(conn, params),
         :ok <- CacheVolumes.mark_docker_seen(params) do
      send_resp(conn, :no_content, "")
    else
      _ -> send_resp(conn, :forbidden, "")
    end
  end

  def report(conn, %{"node_name" => node, "id" => id} = params) do
    case authenticate(conn, params) do
      :ok ->
        case CacheVolumes.report(node, id, params) do
          {:ok, result} ->
            conn |> put_resp_header("cache-control", "no-store") |> json(result)

          {:error, :not_found} ->
            # Metadata is cascaded on account deletion. Agents still fence writers.
            action = if params["state"] == "deleted", do: "forget", else: "delete"
            conn |> put_resp_header("cache-control", "no-store") |> json(%{action: action})

          _ ->
            send_resp(conn, :forbidden, "")
        end

      _ ->
        send_resp(conn, :forbidden, "")
    end
  end

  def report(conn, _), do: send_resp(conn, :bad_request, "")

  def image(conn, %{"node_name" => node, "id" => id} = params) do
    with :ok <- authenticate(conn, params),
         {:ok, result} <- CacheVolumes.image(node, id, params) do
      conn |> put_resp_header("cache-control", "no-store") |> json(result)
    else
      {:error, reason} when reason in [:conflict, :not_found] -> send_resp(conn, :conflict, "")
      {:error, :unavailable} -> send_resp(conn, :service_unavailable, "")
      _ -> send_resp(conn, :forbidden, "")
    end
  end

  def image(conn, _), do: send_resp(conn, :bad_request, "")

  # The custom HEADs and job images a Linux host should prefetch
  # (`VolumePrefetch.for_node/2`).
  def masters(conn, %{"node_name" => node} = params) when is_binary(node) and node != "" do
    case authenticate(conn, params) do
      :ok ->
        masters =
          Enum.map(VolumePrefetch.for_node(node, :linux), fn master ->
            Map.take(master, [
              :kind,
              :id,
              :account_id,
              :scope,
              :generation,
              :image_digest,
              :content_digest,
              :volume_bytes,
              :head_size_bytes,
              :reason,
              :image,
              :checkout_generation,
              :clone_url,
              :default_branch,
              :uid,
              :volume_key
            ])
          end)

        conn |> put_resp_header("cache-control", "no-store") |> json(%{masters: masters})

      _ ->
        send_resp(conn, :forbidden, "")
    end
  end

  def masters(conn, _), do: send_resp(conn, :bad_request, "")

  # The GitHub Actions cache entry a running job restores (`ActionsCache.lookup/1`).
  def actions_cache_lookup(conn, params) do
    with :ok <- authenticate(conn, params),
         {:ok, entry} <- ActionsCache.lookup(params) do
      conn |> put_resp_header("cache-control", "no-store") |> json(%{entry: entry})
    else
      error -> actions_cache_error(conn, error)
    end
  end

  # Whether the agent sends the job's cache requests to itself
  # (`ActionsCache.enabled/1`).
  def actions_cache_enabled(conn, params) do
    with :ok <- authenticate(conn, params),
         {:ok, enabled} <- ActionsCache.enabled(params) do
      conn |> put_resp_header("cache-control", "no-store") |> json(%{enabled: enabled})
    else
      error -> actions_cache_error(conn, error)
    end
  end

  def actions_cache_reserve(conn, params) do
    with :ok <- authenticate(conn, params),
         {:ok, id} <- ActionsCache.reserve(params) do
      conn |> put_resp_header("cache-control", "no-store") |> json(%{id: id})
    else
      error -> actions_cache_error(conn, error)
    end
  end

  # Where the agent uploads an entry it received (`ActionsCache.upload/1`).
  def actions_cache_upload(conn, params) do
    with :ok <- authenticate(conn, params),
         {:ok, upload} <- ActionsCache.upload(params) do
      conn |> put_resp_header("cache-control", "no-store") |> json(upload)
    else
      error -> actions_cache_error(conn, error)
    end
  end

  def actions_cache_commit(conn, params) do
    with :ok <- authenticate(conn, params),
         :ok <- ActionsCache.commit(params) do
      send_resp(conn, :no_content, "")
    else
      error -> actions_cache_error(conn, error)
    end
  end

  defp actions_cache_error(conn, {:error, :pending}) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_header("retry-after", "1")
    |> put_status(425)
    |> json(%{error: "job execution pending"})
  end

  defp actions_cache_error(conn, {:error, :conflict}), do: send_resp(conn, :conflict, "")
  defp actions_cache_error(conn, {:error, :not_found}), do: send_resp(conn, :not_found, "")
  defp actions_cache_error(conn, _), do: send_resp(conn, :forbidden, "")

  # The agent's token must be bound to the node the request names: a pod-bound
  # token (the Linux agent's) or a Node-bound one (a macOS host's) carries it.
  # Without this, one node's token speaks for every pod in the fleet.
  defp authenticate(conn, %{"node_name" => node}) when is_binary(node) and node != "" do
    namespace = Application.get_env(:tuist, :runner_cache_volumes_namespace, Environment.runners_namespace())
    name = Application.get_env(:tuist, :runner_cache_volumes_sa_name, "tuist-runner-cache-volumes")
    username = "system:serviceaccount:#{namespace}:#{name}"

    with ["Bearer " <> token] <- get_req_header(conn, "authorization"),
         {:ok, %{username: ^username, extra: %{@node_name_extra => [^node]}}} <-
           K8sClient.create_bound_token_review(token, nil) do
      :ok
    else
      _ -> {:error, :unauthorized}
    end
  end

  defp authenticate(_conn, _params), do: {:error, :unauthorized}
end
