defmodule Tuist.Kubernetes.Client do
  @moduledoc """
  Small Kubernetes API client used by two unrelated subsystems on
  the server:

    * **Kura provisioner / Kura controller**: generic verbs
      (`get/2`, `replace/3`, `patch/3`, `delete/2`, `apply/2`) +
      Kura-instance helpers, with both in-cluster ServiceAccount
      auth and explicit kubeconfig support for local controller/dev use.

    * **Runner dispatch**: domain-specific helpers
      (`create_token_review/1`, `get_service_account/2`,
      `get_runner_pool/2`, `list_runner_pools/1`, `list_pods/2`,
      `patch_pod/3`) that drive the SA-token-authenticated
      dispatch endpoint and stamp owner labels at claim time.

  Both surfaces share the same auth + request infrastructure
  (`request/3` + `config/1`). In-cluster auth uses the projected
  ServiceAccount mount at `/var/run/secrets/kubernetes.io/serviceaccount`;
  local controller/dev paths can pass an explicit kubeconfig via
  `opts[:mode] = :kubeconfig`.
  """

  require Logger

  @service_account_dir "/var/run/secrets/kubernetes.io/serviceaccount"
  @token_path Path.join(@service_account_dir, "token")
  @ca_path Path.join(@service_account_dir, "ca.crt")
  @field_manager "tuist-server"
  @resize_conflict_attempts 4
  @resize_conflict_backoff_ms 250

  # ----- Generic verbs (used by Kura) -----

  @doc """
  GETs `path`. `opts` are the client-config options (`:mode`, `:kubeconfig`,
  …) and may carry `:timeout`, which bounds the read the way every other
  read here is bounded — Req's defaults (15 s receive timeout, transient-GET
  retries) otherwise let one hung apiserver hold the caller for the better
  part of a minute, which is longer than some callers' own deadlines.
  """
  def get(path, opts \\ []) when is_binary(path) do
    request(:get, path, opts: opts, timeout: opts[:timeout])
  end

  def replace(path, body, opts \\ []) when is_binary(path) and is_map(body) do
    request(:put, path,
      opts: opts,
      body: JSON.encode!(body),
      headers: [{"content-type", "application/json"}]
    )
  end

  def patch(path, operations, opts \\ []) when is_binary(path) and is_list(operations) do
    request(:patch, path,
      opts: opts,
      timeout: opts[:timeout],
      body: JSON.encode!(operations),
      headers: [{"content-type", "application/json-patch+json"}]
    )
  end

  def delete(path, opts \\ []) when is_binary(path) do
    case request(:delete, path, opts: opts) do
      {:ok, _body} -> :ok
      {:error, :not_found} -> {:error, :not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  def apply(manifest, opts \\ []) when is_map(manifest) do
    with {:ok, path} <- manifest_path(manifest) do
      body = Ymlr.document!(manifest)

      request(:patch, path,
        opts: opts,
        body: body,
        query: %{"fieldManager" => @field_manager, "force" => "true"},
        headers: [{"content-type", "application/apply-patch+yaml"}]
      )
    end
  end

  def get_kura_instance(namespace, name, opts \\ []) do
    get("/apis/kura.tuist.dev/v1alpha1/namespaces/#{namespace}/kurainstances/#{name}", opts)
  end

  def delete_kura_instance(namespace, name, opts \\ []) do
    delete("/apis/kura.tuist.dev/v1alpha1/namespaces/#{namespace}/kurainstances/#{name}", opts)
  end

  def list_kura_instances(namespace, opts \\ []) do
    case request(:get, "/apis/kura.tuist.dev/v1alpha1/namespaces/#{namespace}/kurainstances",
           opts: opts,
           timeout: opts[:timeout]
         ) do
      {:ok, %{"items" => items}} -> {:ok, items}
      {:error, _} = err -> err
    end
  end

  # ----- Runner dispatch helpers -----

  # Audience the runner-issued SA token must claim AND the
  # TokenReview must validate against. Tart-kubelet mints the
  # token with `Audiences: [@dispatch_audience]`; the apiserver
  # accepts the token only if it carries this audience (and any
  # configured projected-volume audiences). A leaked guest token
  # is therefore single-purpose: it can talk to this dispatch
  # endpoint and nothing else — in particular, it is NOT a
  # default-audience credential for the K8s API server.
  @dispatch_audience "tuist-runners-dispatch"

  @doc """
  Returns the audience the runner ServiceAccount token must
  carry. Kept as a single source of truth so tart-kubelet (which
  reads this via a CLI flag baked into the controller) and the
  dispatch endpoint always agree.
  """
  def runner_dispatch_audience, do: @dispatch_audience

  @doc """
  POSTs a TokenReview for `token` and returns
  `{:ok, %{namespace: ns, name: sa_name, uid: uid}}` when the
  apiserver authenticates the token AND the principal is a
  ServiceAccount (we reject user / node tokens here so a leaked
  kubeconfig can't impersonate a runner).

  The TokenReview request carries an expected `audiences`
  list so the apiserver rejects tokens that don't claim the
  dispatch audience. Without this, a default-audience SA token
  leaked from the guest VM (it lives on disk at
  `/etc/tuist-sa-token`, readable by the customer-controlled
  job) could be replayed against the K8s API. With it, the
  token only validates here.

  Returns `{:error, :unauthenticated}` when TokenReview rejects
  the token, `{:error, :not_service_account}` when authenticated
  but not an SA, or `{:error, _}` on transport / non-2xx errors.
  """
  def create_token_review(token, opts \\ []) when is_binary(token) do
    create_audience_token_review(token, @dispatch_audience, opts)
  end

  # Audience the sandboxd DaemonSet's projected SA token carries when it
  # dials the node WebSocket endpoint. Same single-purpose reasoning as
  # the dispatch audience: the token validates here and nowhere else.
  @sandbox_node_audience "tuist-sandboxes"

  def sandbox_node_audience, do: @sandbox_node_audience

  @doc """
  TokenReview for the sandboxd node connection. Same contract as
  `create_token_review/2` but validated against the `tuist-sandboxes`
  audience.
  """
  def create_sandbox_node_token_review(token, opts \\ []) when is_binary(token) do
    create_audience_token_review(token, @sandbox_node_audience, opts)
  end

  def create_amp_provider_token_review(token, opts \\ []) when is_binary(token) do
    create_audience_token_review(token, "tuist-amp-orbs", opts)
  end

  # Audience of the projected token a Claude Code orchestrator workload hands
  # Tuist with each work order. Must match `Tuist.Sandboxes.ClaudeCodeRuntime`.
  def create_claude_code_provider_token_review(token, opts \\ []) when is_binary(token) do
    create_audience_token_review(token, "tuist-claude-code-runners", opts)
  end

  # Audience of the token a macOS runner host mints for its own per-machine
  # ServiceAccount to list the cache masters it should prefetch. Distinct from
  # the dispatch audience, which every guest holds a token for: the list carries
  # download URLs for every account on the host's fleet. Must match
  # `RunnerHostAudience` in tart-kubelet.
  @runner_host_audience "tuist-runner-host"

  def runner_host_audience, do: @runner_host_audience

  @doc """
  TokenReview for a runner host's own ServiceAccount token, which must claim
  the `tuist-runner-host` audience. Returns the same shape as
  `create_token_review/2`.
  """
  def create_runner_host_token_review(token, opts \\ []) when is_binary(token) do
    create_audience_token_review(token, @runner_host_audience, opts)
  end

  defp create_audience_token_review(token, audience, opts) do
    body =
      JSON.encode!(%{
        "apiVersion" => "authentication.k8s.io/v1",
        "kind" => "TokenReview",
        "spec" => %{
          "token" => token,
          "audiences" => [audience]
        }
      })

    case request(:post, "/apis/authentication.k8s.io/v1/tokenreviews",
           opts: opts,
           body: body,
           headers: [{"content-type", "application/json"}]
         ) do
      {:ok, %{"status" => %{"authenticated" => true, "user" => user, "audiences" => audiences}}}
      when is_list(audiences) ->
        # Defense in depth: the apiserver already rejects tokens
        # that don't claim our audience (returns authenticated:
        # false), but if the request audience filtering is ever
        # accidentally widened, the response carries the
        # subset that did validate — fail-closed if our audience
        # isn't in the list.
        if audience in audiences do
          parse_sa_principal(user)
        else
          {:error, :unauthenticated}
        end

      {:ok, %{"status" => %{"authenticated" => true, "user" => user}}} ->
        if audience in ["tuist-amp-orbs", "tuist-claude-code-runners"],
          do: {:error, :unauthenticated},
          else: parse_sa_principal(user)

      {:ok, %{"status" => %{"authenticated" => false}}} ->
        {:error, :unauthenticated}

      {:ok, %{"status" => %{"error" => _}}} ->
        # Apiserver omits `authenticated` when validation itself
        # fails (expired SA token, rotated signing key, malformed
        # JWT). Fail closed: treat as unauthenticated.
        {:error, :unauthenticated}

      {:error, _} = err ->
        err
    end
  end

  @doc """
  TokenReview for a token that must claim `audience`, returning the
  authenticated user's `username`, `uid`, and `extra` (for a pod-bound
  ServiceAccount token, `extra` carries the node it was issued on under
  `authentication.kubernetes.io/node-name`). Unlike `create_token_review/2`,
  this does not narrow the principal to a ServiceAccount; the caller compares
  the username itself.

  A nil `audience` reviews the token for the apiserver's own audiences, as a
  Pod's automounted token claims.

  Returns `{:error, :unauthenticated}` when the token is rejected or does not
  claim `audience`.
  """
  def create_bound_token_review(token, audience, opts \\ [])
      when is_binary(token) and (is_binary(audience) or is_nil(audience)) do
    # No audiences means the apiserver's own.
    audiences = List.wrap(audience)

    body =
      JSON.encode!(%{
        "apiVersion" => "authentication.k8s.io/v1",
        "kind" => "TokenReview",
        "spec" => %{"token" => token, "audiences" => audiences}
      })

    case request(:post, "/apis/authentication.k8s.io/v1/tokenreviews",
           opts: opts,
           body: body,
           headers: [{"content-type", "application/json"}],
           timeout: opts[:timeout]
         ) do
      {:ok, %{"status" => %{"authenticated" => true, "user" => %{"username" => username} = user} = status}}
      when is_binary(username) ->
        if Enum.all?(audiences, &(&1 in (status["audiences"] || audiences))) do
          {:ok, %{username: username, uid: user["uid"], extra: Map.get(user, "extra") || %{}}}
        else
          {:error, :unauthenticated}
        end

      {:ok, %{"status" => _status}} ->
        {:error, :unauthenticated}

      {:error, _} = error ->
        error
    end
  end

  @doc """
  TokenReview variant for the runners-controller calling the
  `desired_replicas` endpoint. Unlike `create_token_review/1`, this
  does NOT require the `tuist-runners-dispatch` audience — the
  controller mounts its SA token at the standard projected path
  (default audience = kube-apiserver), not via a custom
  audience-scoped projected volume the way tart-kubelet does for
  runner Pods.

  The audience filter is intentionally absent. The endpoint
  returns aggregate scaling signals (claimed / queued / p95
  counts) and is read-only, so accepting any valid in-cluster SA
  token is a sane authentication bar — anyone with cluster-side
  workload access could read the same data via the K8s API
  anyway. The strict-audience pattern stays scoped to dispatch,
  where the principal also gates JIT minting against a specific
  customer's GitHub Actions runner.
  """
  def create_controller_token_review(token, opts \\ []) when is_binary(token) do
    body =
      JSON.encode!(%{
        "apiVersion" => "authentication.k8s.io/v1",
        "kind" => "TokenReview",
        "spec" => %{"token" => token}
      })

    case request(:post, "/apis/authentication.k8s.io/v1/tokenreviews",
           opts: opts,
           body: body,
           headers: [{"content-type", "application/json"}]
         ) do
      {:ok, %{"status" => %{"authenticated" => true, "user" => user}}} ->
        parse_sa_principal(user)

      {:ok, %{"status" => %{"authenticated" => false}}} ->
        {:error, :unauthenticated}

      {:ok, %{"status" => %{"error" => _}}} ->
        {:error, :unauthenticated}

      {:error, _} = err ->
        err
    end
  end

  @doc """
  GETs a ServiceAccount by name from `namespace`. The dispatch
  endpoint reads `metadata.labels["tuist.dev/runner-pool"]` to
  resolve which pool the SA-as-caller is authorized for.
  """
  def get_service_account(namespace, name) when is_binary(namespace) and is_binary(name) do
    get("/api/v1/namespaces/#{namespace}/serviceaccounts/#{name}")
  end

  @doc """
  GETs a single RunnerPool CR by name. Returns the decoded JSON map
  on success; the caller pulls `spec.dispatchLabel` (and other
  spec fields) to drive the JIT mint.
  """
  def get_runner_pool(namespace, name) when is_binary(namespace) and is_binary(name) do
    get("/apis/tuist.dev/v1alpha1/namespaces/#{namespace}/runnerpools/#{name}")
  end

  @doc """
  LISTs RunnerPool CRs in `namespace`. The dispatch webhook
  handler iterates the result to find a pool whose
  `spec.dispatchLabel` matches the incoming workflow_job's labels.
  """
  def list_runner_pools(namespace) when is_binary(namespace) do
    case get("/apis/tuist.dev/v1alpha1/namespaces/#{namespace}/runnerpools") do
      {:ok, %{"items" => items}} -> {:ok, items}
      {:error, _} = err -> err
    end
  end

  @doc """
  LISTs Pods in `namespace` matching `label_selector`. Used by
  `Tuist.Runners.dispatch_for_sa` to count in-flight Pods per
  customer (Pods labeled `tuist.dev/runner-pool-owner=<owner>`)
  before claiming a queue entry, to enforce `max_concurrent`.
  """
  def list_pods(namespace, label_selector, opts \\ []) when is_binary(namespace) and is_binary(label_selector) do
    case request(:get, "/api/v1/namespaces/#{namespace}/pods",
           query: %{"labelSelector" => label_selector},
           timeout: opts[:timeout]
         ) do
      {:ok, %{"items" => items}} -> {:ok, items}
      {:error, _} = err -> err
    end
  end

  @doc """
  The last `tail_lines` lines of `container`'s log in Pod `name`, as text.
  """
  def pod_log(namespace, name, container, tail_lines, opts \\ []) do
    case request(:get, "/api/v1/namespaces/#{namespace}/pods/#{name}/log",
           query: %{"container" => container, "tailLines" => tail_lines},
           timeout: opts[:timeout]
         ) do
      {:ok, log} when is_binary(log) -> {:ok, log}
      {:ok, _other} -> {:ok, ""}
      {:error, _} = err -> err
    end
  end

  @doc """
  LISTs Pods on `node`, across every namespace.

  Kura egress capacity reads this rather than a namespace-and-label list because
  what bounds a tenant's floor is everything reserved on its box, whoever put it
  there. A list narrowed to the pods this control plane knows about would answer
  the question it can already answer, and silently overstate the room left by
  whatever it does not label.

  The server SA is granted cluster-wide `pods: [list]` by the
  kura-controller's node-reads ClusterRole.
  """
  def list_pods_on_node(node, opts \\ []) when is_binary(node) do
    selector = "spec.nodeName=#{node},status.phase!=Succeeded,status.phase!=Failed"

    case request(:get, "/api/v1/pods", query: %{"fieldSelector" => selector}, timeout: opts[:timeout]) do
      {:ok, %{"items" => items}} -> {:ok, items}
      {:error, _} = err -> err
    end
  end

  @doc """
  GETs a single Pod by name from `namespace`. The dispatch endpoint
  reads `spec.containers[0].image` to compare the polling Pod's
  image against the RunnerPool's spec.image — when the chart bumps
  the digest pin, idle Running Pods on the old image return 410
  Gone to drain themselves.
  """
  def get_pod(namespace, name) when is_binary(namespace) and is_binary(name) do
    get("/api/v1/namespaces/#{namespace}/pods/#{name}")
  end

  @doc """
  Watches one Pod from `resource_version` and calls `fun` with the Pod of
  every change until it returns `{:halt, result}` (`:cont` keeps watching),
  for at most `timeout_ms`. A resize waits on this rather than polling: the
  kubelet writes the Pod's status about 100 to 200 ms after the resize, and
  a 50 ms poll answered up to a poll and a read later. Returns
  `{:ok, result}`, `{:error, :timeout}` when nothing settled in time, or
  `{:error, reason}`, such as `:expired` for a version the API server no
  longer keeps (410 Gone).
  """
  def watch_pod(namespace, name, resource_version, timeout_ms, fun, opts \\ [])
      when is_binary(namespace) and is_binary(name) and is_binary(resource_version) and is_integer(timeout_ms) and
             is_function(fun, 1) do
    into = fn {:data, data}, {request, response} ->
      watch_chunk(data, request, response, fun)
    end

    case request(:get, "/api/v1/namespaces/#{namespace}/pods",
           opts: opts,
           timeout: timeout_ms,
           into: into,
           query: %{
             "watch" => "1",
             "fieldSelector" => "metadata.name=#{name}",
             "resourceVersion" => resource_version,
             "timeoutSeconds" => Integer.to_string(max(div(timeout_ms + 999, 1000), 1))
           }
         ) do
      {:ok, %Req.Response{private: %{watch_result: result}}} -> result
      {:ok, %Req.Response{}} -> {:error, :timeout}
      {:error, %Req.TransportError{reason: :timeout}} -> {:error, :timeout}
      {:error, reason} -> {:error, reason}
    end
  end

  # Watch events arrive as JSON lines that a chunk can split anywhere.
  defp watch_chunk(_data, request, %Req.Response{status: status} = response, _fun) when status != 200,
    do: {:halt, {request, Req.Response.put_private(response, :watch_result, {:error, {:watch_status, status}})}}

  defp watch_chunk(data, request, response, fun) do
    {rest, lines} =
      (Req.Response.get_private(response, :watch_buffer, "") <> data) |> String.split("\n") |> List.pop_at(-1)

    response = Req.Response.put_private(response, :watch_buffer, rest)

    Enum.reduce_while(lines, {:cont, {request, response}}, fn line, {:cont, {request, response}} ->
      case watch_event(line, fun) do
        :cont -> {:cont, {:cont, {request, response}}}
        result -> {:halt, {:halt, {request, Req.Response.put_private(response, :watch_result, result)}}}
      end
    end)
  end

  defp watch_event("", _fun), do: :cont

  defp watch_event(line, fun) do
    case JSON.decode(line) do
      {:ok, %{"type" => type, "object" => pod}} when type in ["ADDED", "MODIFIED"] ->
        case fun.(pod) do
          {:halt, result} -> {:ok, result}
          :cont -> :cont
        end

      {:ok, %{"type" => "ERROR", "object" => %{"code" => 410}}} ->
        {:error, :expired}

      {:ok, %{"type" => "ERROR", "object" => status}} ->
        {:error, {:watch_error, status}}

      {:ok, %{"type" => "DELETED"}} ->
        {:error, :not_found}

      _other ->
        :cont
    end
  end

  @doc """
  GETs a PersistentVolumeClaim by name from `namespace`. Kura capacity reads a
  replica's data claim to tell a volume a resize will replace from one large
  enough to keep, which keeps its replica on the node it is bound to. The
  server SA is granted `persistentvolumeclaims: [get]` in the Kura namespace.
  """
  def get_persistent_volume_claim(namespace, name, opts \\ []) when is_binary(namespace) and is_binary(name) do
    get("/api/v1/namespaces/#{namespace}/persistentvolumeclaims/#{name}", opts)
  end

  @doc """
  GETs a PersistentVolume by name. The Kura volume key endpoint reads a
  volume's CSI driver, node affinity, and claim to decide whether the calling
  node may open it. The server SA needs `persistentvolumes: [get]`.
  """
  def get_persistent_volume(name, opts \\ []) when is_binary(name) do
    get("/api/v1/persistentvolumes/#{name}", opts)
  end

  @doc """
  LISTs PersistentVolumes, which are cluster-scoped. Kura capacity reads them to
  find node-local volumes no pod requests any more, such as a quarantined
  replica's retained volume, whose bytes still sit on a cache node's disk. The
  server SA is granted `persistentvolumes: [list]` by its cluster-reads
  ClusterRole.
  """
  def list_persistent_volumes(opts \\ []) do
    case request(:get, "/api/v1/persistentvolumes", timeout: opts[:timeout]) do
      {:ok, %{"items" => items}} -> {:ok, items}
      {:error, _} = err -> err
    end
  end

  @doc """
  Reads a Node. Dispatch uses this to read the cache-volume labels
  runner hosts advertise, so it can hand a polling runner a job whose
  cache volumes are already resident there. The
  server SA is granted `nodes: [get, list]` by the runners-fleet-reader
  ClusterRole.
  """
  def get_node(name, opts \\ []) when is_binary(name) do
    request(:get, "/api/v1/nodes/#{name}", timeout: opts[:timeout])
  end

  @doc """
  Lists Nodes carrying `label_selector`. Kura capacity uses this to count the
  machines installed in a region rather than reading a hand-maintained count,
  which drifts the moment a pool is scaled and drifts in the direction that
  overcommits. The server SA is granted `nodes: [get, list]` by the
  runners-fleet-reader ClusterRole.
  """
  def list_nodes(label_selector, opts \\ []) when is_binary(label_selector) do
    request(:get, "/api/v1/nodes", query: %{labelSelector: label_selector}, timeout: opts[:timeout])
  end

  @doc """
  Strategic-merge PATCHes a Pod. The dispatch endpoint uses this
  to stamp owner labels on a polling Pod at the moment it claims
  a queue entry, so subsequent `max_concurrent` counts include
  the Pod immediately.
  """
  def patch_pod(namespace, name, patch_body) when is_binary(namespace) and is_binary(name) and is_map(patch_body) do
    request(:patch, "/api/v1/namespaces/#{namespace}/pods/#{name}",
      body: JSON.encode!(patch_body),
      headers: [{"content-type", "application/strategic-merge-patch+json"}]
    )
  end

  @doc """
  Resizes a sandboxd Pod's memory in place through the Pod's `resize`
  subresource, request and limit together so the Pod keeps its QoS class.
  The kubelet applies a resize that fits the node at once and defers one
  that does not until room frees; the scheduler counts the requested size
  either way, so no runner Pod is placed into memory a pending growth
  claims. The server SA is granted `pods/resize: [get, patch]` in the
  sandboxes namespace.
  """
  def resize_sandbox_daemon_memory(namespace, name, bytes, opts \\ [])
      when is_binary(namespace) and is_binary(name) and is_integer(bytes) and bytes > 0 do
    resize_sandbox_daemon_memory(namespace, name, bytes, opts, @resize_conflict_attempts)
  end

  # The kubelet rewrites the Pod's status, more than once, while it applies a
  # resize, such as the CPU one `Capacity.reconcile_allocation/1` sends just
  # before this, which moves its resourceVersion between the read and the
  # write. The caller holds the node's lock, so a fresh read is still the
  # latest. An immediate single reread lost that race 11 times on 2026-12-10,
  # each failing a `ReclaimCapacityWorker` run.
  defp resize_sandbox_daemon_memory(namespace, name, bytes, opts, attempts) do
    case patch_sandbox_daemon_memory(namespace, name, bytes, opts) do
      {:error, "Kubernetes API patch " <> _ = reason} = conflict ->
        if attempts > 1 and String.contains?(reason, " returned 409:") do
          Process.sleep(@resize_conflict_backoff_ms)
          resize_sandbox_daemon_memory(namespace, name, bytes, opts, attempts - 1)
        else
          conflict
        end

      result ->
        result
    end
  end

  defp patch_sandbox_daemon_memory(namespace, name, bytes, opts) do
    quantity = Integer.to_string(bytes)
    path = "/api/v1/namespaces/#{namespace}/pods/#{name}"

    # Fence delayed requests at the API server too. A timeout can leave a
    # PATCH in flight after the caller released its database lock; that write
    # must conflict if a newer resize or Pod replacement has already landed.
    case request(:get, path, opts: opts, timeout: 5_000) do
      {:ok, %{"metadata" => %{"resourceVersion" => version, "uid" => uid}} = pod}
      when is_binary(version) and is_binary(uid) ->
        # Placements waiting on one growth each ask for it again; a Pod that
        # already asks for the size needs no write, unless a CPU raise the
        # kubelet deferred is holding the resize up.
        case memory_resize(pod, name, quantity) do
          :unchanged ->
            {:ok, pod}

          resources ->
            request(:patch, path <> "/resize",
              opts: opts,
              timeout: 5_000,
              body:
                JSON.encode!(%{
                  metadata: %{resourceVersion: version, uid: uid},
                  spec: %{containers: [%{name: sandbox_vm_container(pod), resources: resources}]}
                }),
              headers: [{"content-type", "application/strategic-merge-patch+json"}]
            )
        end

      {:error, reason} ->
        {:error, reason}

      {:ok, _invalid_pod} ->
        {:error, :invalid_pod}
    end
  end

  defp memory_resize(pod, name, quantity) do
    limits = %{memory: quantity}

    case deferred_cpu_raise(pod) do
      nil ->
        if memory_resources(pod) == %{"requests" => quantity, "limits" => quantity},
          do: :unchanged,
          else: %{requests: %{memory: quantity}, limits: limits}

      {requested, allocated} ->
        Logger.info("kubernetes: dropped a deferred CPU raise from a sandbox daemon memory resize",
          pod: name,
          memory_bytes: quantity,
          reason: "cpu request #{requested}m deferred, asked for the allocated #{allocated}m"
        )

        %{requests: %{memory: quantity, cpu: "#{allocated}m"}, limits: limits}
    end
  end

  # The kubelet admits a Pod's resize as a whole, so a CPU request it
  # deferred (`Capacity.sync_cpu/1` raising it on a node whose CPU CI holds)
  # defers every memory resize sent after it as OutOfcpu, until runners
  # retire: p50 90 s, p90 about 18 minutes in production (December 2026).
  # A memory resize therefore asks for the CPU the kubelet allocated, and
  # the server raises the request again once the memory is in. Returns
  # `{requested, allocated}` in millicores, or nil when no raise is pending.
  defp deferred_cpu_raise(pod) do
    case sandboxd_cpu_request(pod) do
      {:ok, requested} ->
        allocated = sandboxd_cpu_allocated(pod, requested)
        if requested > allocated, do: {requested, allocated}

      {:error, _no_request} ->
        nil
    end
  end

  defp memory_resources(pod) do
    pod
    |> get_in(["spec", "containers"])
    |> List.wrap()
    |> Enum.find(%{}, &(&1["name"] == sandbox_vm_container(pod)))
    |> Map.get("resources", %{})
    |> Map.new(fn {kind, values} -> {kind, values["memory"]} end)
  end

  @doc """
  Resizes the CPU request of a sandbox daemon Pod's VM container
  (`sandbox_vm_container/1`) in place, leaving its memory and its absent CPU limit alone. `target` gets the
  CPU the kubelet has allocated the container in millicores (its request
  while nothing is pending) and returns the request to ask for; nothing is
  written when the Pod already asks for it. Fenced like
  `resize_sandbox_daemon_memory/4`: the PATCH carries the resourceVersion
  and UID the current request was read at. Returns
  `{:ok, millicores, applied?}`: the request the Pod asks for afterwards and
  whether the kubelet has already allocated it.
  """
  def resize_sandbox_daemon_cpu(namespace, name, target, opts \\ [])
      when is_binary(namespace) and is_binary(name) and is_function(target, 1) do
    path = "/api/v1/namespaces/#{namespace}/pods/#{name}"

    with {:ok, %{"metadata" => %{"resourceVersion" => version, "uid" => uid}} = pod}
         when is_binary(version) and is_binary(uid) <- request(:get, path, opts: opts, timeout: 5_000),
         {:ok, requested} <- sandboxd_cpu_request(pod) do
      allocated = sandboxd_cpu_allocated(pod, requested)

      case target.(allocated) do
        ^requested ->
          {:ok, requested, requested == allocated}

        milli when is_integer(milli) and milli > 0 ->
          resources = %{requests: %{cpu: "#{milli}m"}}

          with {:ok, _pod} <-
                 request(:patch, path <> "/resize",
                   opts: opts,
                   timeout: 5_000,
                   body:
                     JSON.encode!(%{
                       metadata: %{resourceVersion: version, uid: uid},
                       spec: %{containers: [%{name: sandbox_vm_container(pod), resources: resources}]}
                     }),
                   headers: [{"content-type", "application/strategic-merge-patch+json"}]
                 ) do
            {:ok, milli, false}
          end
      end
    else
      {:error, reason} -> {:error, reason}
      {:ok, _invalid_pod} -> {:error, :invalid_pod}
    end
  end

  @doc """
  The container of a sandbox daemon Pod whose cgroup holds the VMs, and so
  the one the server resizes: `vmm` once the Pod runs Firecracker in its own
  container, which outlives a `sandboxd` image upgrade, else `sandboxd`.
  Takes the Pod (or its spec) as the API returns it.
  """
  def sandbox_vm_container(%{"spec" => spec}), do: sandbox_vm_container(spec)

  def sandbox_vm_container(%{"containers" => containers}) when is_list(containers) do
    if Enum.any?(containers, &(&1["name"] == "vmm")), do: "vmm", else: "sandboxd"
  end

  def sandbox_vm_container(_pod), do: "sandboxd"

  # What the kubelet admitted, which a deferred growth has not reached yet.
  defp sandboxd_cpu_allocated(pod, requested) do
    pod
    |> get_in(["status", "containerStatuses"])
    |> List.wrap()
    |> Enum.find(&(&1["name"] == sandbox_vm_container(pod)))
    |> case do
      %{"allocatedResources" => %{"cpu" => quantity}} -> quantity
      %{"resources" => %{"requests" => %{"cpu" => quantity}}} -> quantity
      _unreported -> nil
    end
    |> case do
      nil ->
        requested

      quantity ->
        case cpu_milli(quantity) do
          {:ok, milli} -> milli
          {:error, _invalid} -> requested
        end
    end
  end

  defp sandboxd_cpu_request(pod) do
    pod
    |> get_in(["spec", "containers"])
    |> List.wrap()
    |> Enum.find(&(&1["name"] == sandbox_vm_container(pod)))
    |> case do
      %{"resources" => %{"requests" => %{"cpu" => quantity}}} -> cpu_milli(quantity)
      _no_request -> {:error, :invalid_pod}
    end
  end

  defp cpu_milli(quantity) when is_binary(quantity) do
    case Regex.run(~r/^(\d+)m$/, quantity) do
      [_all, milli] ->
        {:ok, String.to_integer(milli)}

      nil ->
        case Float.parse(quantity) do
          {cores, ""} -> {:ok, round(cores * 1000)}
          _other -> {:error, :invalid_pod}
        end
    end
  end

  defp cpu_milli(cores) when is_number(cores), do: {:ok, round(cores * 1000)}

  @doc """
  Deletes a runner Pod and its same-named per-Pod ServiceAccount.
  The runner-pool reconciler creates the two as RunnerPool siblings
  sharing one name (not parent/child), so deleting the Pod alone
  orphans the SA — mirror the controller's `reapRunner` and delete
  both. Used by `OrphanedStampedPodsWorker` to reclaim a Pod the
  reconciler can't scale down (it only reaps idle, un-stamped Pods,
  so an owner-stamped Pod whose claim has been released is otherwise
  pinned forever, holding its node's memory).

  Idempotent: a 404 on either resource (already gone) counts as
  success. Returns `:ok` when both deletes succeed or 404, otherwise
  `{:error, {pod_result, sa_result}}`.
  """
  def delete_runner(namespace, name, opts \\ []) when is_binary(namespace) and is_binary(name) do
    pod_result = delete("/api/v1/namespaces/#{namespace}/pods/#{name}", opts)
    sa_result = delete("/api/v1/namespaces/#{namespace}/serviceaccounts/#{name}", opts)

    case {ok_or_absent(pod_result), ok_or_absent(sa_result)} do
      {:ok, :ok} -> :ok
      _ -> {:error, {pod_result, sa_result}}
    end
  end

  defp ok_or_absent(:ok), do: :ok
  defp ok_or_absent({:error, :not_found}), do: :ok
  defp ok_or_absent(other), do: other

  # ----- Manifest dispatch -----

  defp manifest_path(%{
         "apiVersion" => "kura.tuist.dev/v1alpha1",
         "kind" => "KuraInstance",
         "metadata" => %{"namespace" => namespace, "name" => name}
       }) do
    {:ok, "/apis/kura.tuist.dev/v1alpha1/namespaces/#{namespace}/kurainstances/#{name}"}
  end

  defp manifest_path(%{
         "apiVersion" => "v1",
         "kind" => "Secret",
         "metadata" => %{"namespace" => namespace, "name" => name}
       }) do
    {:ok, "/api/v1/namespaces/#{namespace}/secrets/#{name}"}
  end

  defp manifest_path(%{
         "apiVersion" => "v1",
         "kind" => "ServiceAccount",
         "metadata" => %{"namespace" => namespace, "name" => name}
       }) do
    {:ok, "/api/v1/namespaces/#{namespace}/serviceaccounts/#{name}"}
  end

  defp manifest_path(%{
         "apiVersion" => "apps/v1",
         "kind" => "Deployment",
         "metadata" => %{"namespace" => namespace, "name" => name}
       }) do
    {:ok, "/apis/apps/v1/namespaces/#{namespace}/deployments/#{name}"}
  end

  defp manifest_path(%{
         "apiVersion" => "batch/v1",
         "kind" => "Job",
         "metadata" => %{"namespace" => namespace, "name" => name}
       }) do
    {:ok, "/apis/batch/v1/namespaces/#{namespace}/jobs/#{name}"}
  end

  defp manifest_path(%{
         "apiVersion" => "tuist.dev/v1alpha1",
         "kind" => "RunnerPool",
         "metadata" => %{"namespace" => namespace, "name" => name}
       }) do
    {:ok, "/apis/tuist.dev/v1alpha1/namespaces/#{namespace}/runnerpools/#{name}"}
  end

  defp manifest_path(%{
         "apiVersion" => "v1",
         "kind" => "ConfigMap",
         "metadata" => %{"namespace" => namespace, "name" => name}
       }) do
    {:ok, "/api/v1/namespaces/#{namespace}/configmaps/#{name}"}
  end

  defp manifest_path(%{"kind" => kind}), do: {:error, "unsupported Kubernetes manifest kind #{kind}"}
  defp manifest_path(_), do: {:error, "unsupported Kubernetes manifest"}

  # ----- Request infrastructure -----

  defp request(method, path, options) do
    opts = Keyword.get(options, :opts, [])
    headers = Keyword.get(options, :headers, [{"content-type", "application/json"}])
    query = Keyword.get(options, :query, %{})
    body = Keyword.get(options, :body)

    with {:ok, config} <- config(opts) do
      req_opts =
        maybe_put_body(
          maybe_put_timeout(
            [
              method: method,
              url: url(config, path),
              headers: request_headers(config, headers),
              params: query,
              connect_options: [transport_opts: config.transport_opts]
            ],
            Keyword.get(options, :timeout)
          ),
          body
        )

      # A streamed request (a watch) hands its caller the response, whose
      # `into` function has consumed the body.
      into = Keyword.get(options, :into)
      req_opts = if into, do: Keyword.put(req_opts, :into, into), else: req_opts

      try do
        case Req.request(req_opts) do
          {:ok, %Req.Response{status: 200} = response} when not is_nil(into) ->
            {:ok, response}

          {:ok, %Req.Response{status: status}} when not is_nil(into) ->
            {:error, "Kubernetes API #{method} #{path} returned #{status}"}

          {:ok, %Req.Response{status: status, body: body}} when status in 200..299 ->
            {:ok, body}

          {:ok, %Req.Response{status: 404}} ->
            {:error, :not_found}

          {:ok, %Req.Response{status: status, body: body}} ->
            {:error, "Kubernetes API #{method} #{path} returned #{status}: #{format_body(body)}"}

          {:error, reason} ->
            {:error, reason}
        end
      after
        cleanup_temp_files(config)
      end
    end
  end

  defp kubeconfig_mode?(opts), do: Keyword.get(opts, :mode) in [:kubeconfig, "kubeconfig"]

  defp write_temp(contents, label, extname) do
    with {:ok, path} <- Briefly.create(prefix: "kubernetes-#{label}-", extname: extname),
         :ok <- File.write(path, contents),
         :ok <- File.chmod(path, 0o600) do
      {:ok, path}
    else
      {:error, reason} -> {:error, "failed to write #{label}: #{inspect(reason)}"}
    end
  end

  defp config(opts) do
    if kubeconfig_mode?(opts), do: kubeconfig_config(opts), else: in_cluster_config(opts)
  end

  defp in_cluster_config(opts) do
    with {:ok, host} <- env("KUBERNETES_SERVICE_HOST", opts),
         {:ok, port} <- env("KUBERNETES_SERVICE_PORT", opts),
         {:ok, token} <- service_account_token(opts),
         {:ok, ca_path} <- service_account_ca_path(opts) do
      {:ok, %{host: host, port: port, token: token, transport_opts: [cacertfile: ca_path], temp_paths: []}}
    end
  end

  defp kubeconfig_config(opts) do
    with {:ok, contents} <- kubeconfig_contents(opts),
         {:ok, kubeconfig} <- parse_kubeconfig(contents),
         {:ok, context} <- kubeconfig_current_context(kubeconfig, opts),
         {:ok, cluster} <- kubeconfig_named_entry(kubeconfig, "clusters", context["cluster"]),
         {:ok, user} <- kubeconfig_named_entry(kubeconfig, "users", context["user"]),
         {:ok, token} <- kubeconfig_token(user),
         {:ok, server} <- kubeconfig_server(cluster),
         {:ok, transport_opts, temp_paths} <- kubeconfig_transport_opts(cluster, user) do
      {:ok, %{server: server, token: token, transport_opts: transport_opts, temp_paths: temp_paths}}
    end
  end

  defp kubeconfig_contents(opts) do
    cond do
      contents = Keyword.get(opts, :kubeconfig) -> {:ok, contents}
      path = Keyword.get(opts, :kubeconfig_path) -> kubeconfig_from_path(path)
      true -> {:error, "Kubernetes kubeconfig client mode requires :kubeconfig or :kubeconfig_path"}
    end
  end

  defp kubeconfig_from_path(path) do
    case File.read(path) do
      {:ok, contents} -> {:ok, contents}
      {:error, reason} -> {:error, "cannot read Kubernetes kubeconfig #{path}: #{inspect(reason)}"}
    end
  end

  defp parse_kubeconfig(contents) do
    case YamlElixir.read_from_string(contents) do
      {:ok, kubeconfig} when is_map(kubeconfig) -> {:ok, kubeconfig}
      {:ok, _} -> {:error, "Kubernetes kubeconfig is not a YAML map"}
      {:error, reason} -> {:error, "invalid Kubernetes kubeconfig: #{inspect(reason)}"}
    end
  end

  defp kubeconfig_current_context(kubeconfig, opts) do
    name = Keyword.get(opts, :context) || Map.get(kubeconfig, "current-context")

    kubeconfig_context(kubeconfig, name)
  end

  defp kubeconfig_context(kubeconfig, name) when is_binary(name) and name != "" do
    kubeconfig_named_entry(kubeconfig, "contexts", name)
  end

  defp kubeconfig_context(_kubeconfig, _name), do: {:error, "Kubernetes kubeconfig has no current-context"}

  defp kubeconfig_named_entry(kubeconfig, key, name) when is_binary(name) do
    data_key = kubeconfig_entry_data_key(key)

    kubeconfig
    |> Map.get(key, [])
    |> Enum.find(&(Map.get(&1, "name") == name))
    |> case do
      %{"name" => ^name} = entry -> {:ok, Map.get(entry, data_key, %{})}
      nil -> {:error, "Kubernetes kubeconfig references missing #{String.trim_trailing(key, "s")} #{name}"}
    end
  end

  defp kubeconfig_named_entry(_kubeconfig, key, _name) do
    {:error, "Kubernetes kubeconfig context has no #{String.trim_trailing(key, "s")} name"}
  end

  defp kubeconfig_entry_data_key("clusters"), do: "cluster"
  defp kubeconfig_entry_data_key("contexts"), do: "context"
  defp kubeconfig_entry_data_key("users"), do: "user"

  defp kubeconfig_server(%{"server" => server}) when is_binary(server) and server != "" do
    {:ok, String.trim_trailing(server, "/")}
  end

  defp kubeconfig_server(_), do: {:error, "Kubernetes kubeconfig cluster has no server"}

  defp kubeconfig_token(%{"token" => token}) when is_binary(token) and token != "", do: {:ok, token}

  defp kubeconfig_token(%{"client-certificate-data" => cert, "client-key-data" => key})
       when is_binary(cert) and cert != "" and is_binary(key) and key != "", do: {:ok, nil}

  defp kubeconfig_token(%{"client-certificate" => cert, "client-key" => key})
       when is_binary(cert) and cert != "" and is_binary(key) and key != "", do: {:ok, nil}

  defp kubeconfig_token(_user) do
    {:error, "Kubernetes kubeconfig user must contain token or client certificate credentials"}
  end

  defp kubeconfig_transport_opts(cluster, user) do
    with {:ok, cluster_opts, cluster_paths} <- kubeconfig_cluster_transport_opts(cluster),
         {:ok, user_opts, user_paths} <- kubeconfig_user_transport_opts(user) do
      {:ok, cluster_opts ++ user_opts, cluster_paths ++ user_paths}
    end
  end

  defp kubeconfig_cluster_transport_opts(%{"certificate-authority-data" => data}) when is_binary(data) do
    with {:ok, contents} <- decode_kubeconfig_data(data, "certificate-authority-data"),
         {:ok, path} <- write_temp(contents, "ca", ".crt") do
      {:ok, [cacertfile: path], [path]}
    end
  end

  defp kubeconfig_cluster_transport_opts(%{"certificate-authority" => path}) when is_binary(path) and path != "" do
    {:ok, [cacertfile: path], []}
  end

  defp kubeconfig_cluster_transport_opts(%{"insecure-skip-tls-verify" => true}) do
    {:ok, [verify: :verify_none], []}
  end

  defp kubeconfig_cluster_transport_opts(_), do: {:ok, [], []}

  defp kubeconfig_user_transport_opts(%{"client-certificate-data" => cert_data, "client-key-data" => key_data})
       when is_binary(cert_data) and cert_data != "" and is_binary(key_data) and key_data != "" do
    with {:ok, cert} <- decode_kubeconfig_data(cert_data, "client-certificate-data"),
         {:ok, key} <- decode_kubeconfig_data(key_data, "client-key-data"),
         {:ok, cert_path} <- write_temp(cert, "client-cert", ".crt"),
         {:ok, key_path} <- write_temp(key, "client-key", ".key") do
      {:ok, [certfile: cert_path, keyfile: key_path], [cert_path, key_path]}
    end
  end

  defp kubeconfig_user_transport_opts(%{"client-certificate" => cert_path, "client-key" => key_path})
       when is_binary(cert_path) and cert_path != "" and is_binary(key_path) and key_path != "" do
    {:ok, [certfile: cert_path, keyfile: key_path], []}
  end

  defp kubeconfig_user_transport_opts(_), do: {:ok, [], []}

  defp decode_kubeconfig_data(data, field) do
    case Base.decode64(data, ignore: :whitespace) do
      {:ok, contents} -> {:ok, contents}
      :error -> {:error, "Kubernetes kubeconfig #{field} is not valid base64"}
    end
  end

  defp env(name, opts) do
    env = Keyword.get(opts, :env, System)

    case env.get_env(name) do
      nil -> {:error, "Kubernetes in-cluster env var #{name} is not set"}
      value -> {:ok, value}
    end
  end

  defp service_account_token(opts) do
    path = Keyword.get(opts, :token_path, @token_path)

    case File.read(path) do
      {:ok, token} -> {:ok, String.trim(token)}
      {:error, reason} -> {:error, "cannot read Kubernetes ServiceAccount token #{path}: #{inspect(reason)}"}
    end
  end

  defp service_account_ca_path(opts) do
    path = Keyword.get(opts, :ca_path, @ca_path)

    if File.exists?(path) do
      {:ok, path}
    else
      {:error, "cannot read Kubernetes ServiceAccount CA #{path}"}
    end
  end

  defp request_headers(config, headers) do
    base_headers = [{"accept", "application/json"} | headers]

    case Map.get(config, :token) do
      token when is_binary(token) and token != "" -> [{"authorization", "Bearer #{token}"} | base_headers]
      _ -> base_headers
    end
  end

  defp cleanup_temp_files(%{temp_paths: paths}) do
    Enum.each(paths, &File.rm/1)
  end

  defp url(%{server: server}, path), do: server <> path
  defp url(config, path), do: "https://#{config.host}:#{config.port}#{path}"

  # Bounds a read a caller is waiting on, retries included: Req's defaults are a
  # 15s receive timeout and up to three transient-GET retries, so an apiserver
  # that hangs holds the caller for the better part of a minute.
  defp maybe_put_timeout(req_opts, nil), do: req_opts

  defp maybe_put_timeout(req_opts, timeout) do
    Keyword.merge(req_opts, receive_timeout: timeout, retry: false)
  end

  defp maybe_put_body(req_opts, nil), do: req_opts
  defp maybe_put_body(req_opts, body), do: Keyword.put(req_opts, :body, body)

  defp format_body(body) when is_binary(body), do: String.slice(body, 0, 500)
  defp format_body(body), do: inspect(body, limit: 20)

  defp parse_sa_principal(%{"username" => "system:serviceaccount:" <> rest, "uid" => uid} = user) do
    case String.split(rest, ":", parts: 2) do
      [namespace, name] when namespace != "" and name != "" ->
        {:ok,
         %{
           namespace: namespace,
           name: name,
           uid: uid,
           node_name: bound_node_name(user),
           node_uid: bound_extra(user, "node-uid"),
           pod_uid: bound_extra(user, "pod-uid"),
           pod_name: bound_extra(user, "pod-name")
         }}

      _ ->
        {:error, :not_service_account}
    end
  end

  defp parse_sa_principal(_), do: {:error, :not_service_account}

  # A token projected into a pod carries the node the pod runs on; the
  # TokenReview reports it under this extra key.
  defp bound_node_name(%{"extra" => %{"authentication.kubernetes.io/node-name" => [node_name | _]}})
       when is_binary(node_name), do: node_name

  defp bound_node_name(_user), do: nil

  defp bound_extra(user, key) do
    case get_in(user, ["extra", "authentication.kubernetes.io/" <> key]) do
      [value | _] when is_binary(value) -> value
      _ -> nil
    end
  end
end
