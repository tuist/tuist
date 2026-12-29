defmodule TuistWeb.RunnerCacheVolumesControllerTest do
  use ExUnit.Case, async: true
  use Mimic

  import Plug.Conn

  alias Tuist.Environment
  alias Tuist.Kubernetes.Client, as: K8sClient
  alias Tuist.Runners.ActionsCache
  alias Tuist.Runners.CacheVolumes
  alias Tuist.Runners.ExecutionTokens
  alias Tuist.Runners.VolumePrefetch
  alias TuistWeb.RunnerCacheVolumesController, as: Controller

  defp conn do
    :post |> Plug.Test.conn("/report") |> put_req_header("authorization", "Bearer agent-token")
  end

  # The TokenReview of "agent-token": a token of `username` bound to `node`.
  defp stub_review(username, node) do
    stub(K8sClient, :create_bound_token_review, fn "agent-token", nil ->
      {:ok,
       %{
         username: username,
         uid: "uid",
         extra: if(node, do: %{"authentication.kubernetes.io/node-name" => [node]}, else: %{})
       }}
    end)
  end

  defp stub_agent(node \\ "node") do
    namespace = Application.get_env(:tuist, :runner_cache_volumes_namespace, Environment.runners_namespace())
    name = Application.get_env(:tuist, :runner_cache_volumes_sa_name, "tuist-runner-cache-volumes")
    stub_review("system:serviceaccount:#{namespace}:#{name}", node)
  end

  test "the agent's token speaks only for the node it was issued on" do
    endpoints = [
      authorize: {CacheVolumes, :allocate, 1},
      checkout: {CacheVolumes, :allocate_checkout, 1},
      docker: {CacheVolumes, :allocate_docker, 1},
      docker_seen: {CacheVolumes, :mark_docker_seen, 1},
      grant: {CacheVolumes, :cache_grant, 1},
      execution: {ExecutionTokens, :prove, 1},
      report: {CacheVolumes, :report, 3},
      image: {CacheVolumes, :image, 3},
      masters: {VolumePrefetch, :for_node, 2},
      actions_cache_lookup: {ActionsCache, :lookup, 1},
      actions_cache_enabled: {ActionsCache, :enabled, 1},
      actions_cache_reserve: {ActionsCache, :reserve, 1},
      actions_cache_upload: {ActionsCache, :upload, 1},
      actions_cache_commit: {ActionsCache, :commit, 1}
    ]

    for {module, function, arity} <- Keyword.values(endpoints), do: reject(module, function, arity)
    params = %{"pod_name" => "pod-on-b", "pod_uid" => "uid", "node_name" => "node-b", "id" => Ecto.UUID.generate()}

    # Bound to another node, or to none (a token minted without a bound object).
    for node <- ["node-a", nil], {action, _} <- endpoints do
      stub_agent(node)
      assert apply(Controller, action, [conn(), params]).status == 403, "#{action} with a #{inspect(node)} token"
    end
  end

  test "older agents get 404 for explicit commit modes, which they treat as unsupported" do
    assert %{plug: Controller, plug_opts: :authorize} =
             Phoenix.Router.route_info(
               TuistWeb.Router,
               "POST",
               "/api/internal/runners/cache-volumes/authorize",
               "localhost"
             )

    assert :error =
             Phoenix.Router.route_info(
               TuistWeb.Router,
               "POST",
               "/api/internal/runners/cache-volumes/authorize-commit",
               "localhost"
             )
  end

  test "rejects workflow or unrelated service account credentials before touching storage" do
    stub_review("system:serviceaccount:#{Environment.runners_namespace()}:runner-job", "node")

    result = Controller.report(conn(), %{"node_name" => "node", "id" => Ecto.UUID.generate()})
    assert result.status == 403
  end

  test "workflow credentials cannot obtain image transfer URLs" do
    stub_review("system:serviceaccount:#{Environment.runners_namespace()}:runner-job", "node")

    result = Controller.image(conn(), %{"node_name" => "node", "id" => Ecto.UUID.generate(), "operation" => "download"})
    assert result.status == 403
  end

  test "storage that is unavailable is a 503, which agents retry, and a conflict a 409" do
    stub_agent()
    params = %{"node_name" => "node", "id" => Ecto.UUID.generate(), "operation" => "complete"}

    expect(CacheVolumes, :image, fn "node", _, _ -> {:error, :unavailable} end)
    assert Controller.image(conn(), params).status == 503

    expect(CacheVolumes, :image, fn "node", _, _ -> {:error, :conflict} end)
    assert Controller.image(conn(), params).status == 409
  end

  test "missing token cannot instruct orphan deletion" do
    result = Controller.report(Plug.Test.conn(:post, "/report"), %{"node_name" => "node", "id" => Ecto.UUID.generate()})
    assert result.status == 403
  end

  test "trusted agent can reclaim orphan metadata and receives no-store" do
    stub_agent()
    id = Ecto.UUID.generate()
    expect(CacheVolumes, :report, fn "node", ^id, _ -> {:error, :not_found} end)
    result = Controller.report(conn(), %{"node_name" => "node", "id" => id})
    assert result.status == 200
    assert JSON.decode!(result.resp_body) == %{"action" => "delete"}
    assert get_resp_header(result, "cache-control") == ["no-store"]
  end

  test "trusted agent can forget an orphan only after reporting deleted storage" do
    stub_agent()
    id = Ecto.UUID.generate()
    stub(CacheVolumes, :report, fn "node", ^id, _ -> {:error, :not_found} end)

    for state <- ["allocated", "active", "sealed", "deleted"] do
      result = Controller.report(conn(), %{"node_name" => "node", "id" => id, "state" => state})
      assert result.status == 200
      assert JSON.decode!(result.resp_body) == %{"action" => if(state == "deleted", do: "forget", else: "delete")}
      assert get_resp_header(result, "cache-control") == ["no-store"]
    end
  end

  test "a capacity above the host maximum answers 507 without allocating" do
    stub_agent()

    params = %{
      "node_name" => "node",
      "key" => "cache",
      "requested_volume_bytes" => 50_000_000_000,
      "max_volume_bytes" => 20_000_000_000
    }

    expect(CacheVolumes, :allocate, fn ^params -> {:error, :capacity} end)
    result = Controller.authorize(conn(), params)
    assert result.status == 507
    assert JSON.decode!(result.resp_body) == %{"error" => "capacity"}

    expect(CacheVolumes, :allocate, fn ^params -> {:error, :volume_limit} end)
    assert Controller.authorize(conn(), params).status == 403
  end

  test "allocations carry the chosen capacity and the saved head's size" do
    stub_agent()

    expect(CacheVolumes, :allocate, fn _ ->
      {:ok, %{id: "use", volume_bytes: 50_000_000_000, head_size_bytes: nil}}
    end)

    result = Controller.authorize(conn(), %{"node_name" => "node"})
    assert result.status == 200
    assert JSON.decode!(result.resp_body) == %{"id" => "use", "volume_bytes" => 50_000_000_000, "head_size_bytes" => nil}
  end

  test "only the storage agent can request a checkout" do
    assert %{plug: Controller, plug_opts: :checkout} =
             Phoenix.Router.route_info(
               TuistWeb.Router,
               "POST",
               "/api/internal/runners/cache-volumes/checkout",
               "localhost"
             )

    stub_review("system:serviceaccount:#{Environment.runners_namespace()}:runner-job", "node")

    result = Controller.checkout(conn(), %{"pod_name" => "pod", "node_name" => "node"})
    assert result.status == 403
  end

  test "an unknown checkout request is refused without allocating anything" do
    stub_agent()

    result = Controller.checkout(conn(), %{"node_name" => "node"})
    assert result.status == 403
    assert CacheVolumes.checkout_key() == "checkout"
  end

  test "the storage agent lists the Linux HEADs its node should prefetch" do
    assert %{plug: Controller, plug_opts: :masters} =
             Phoenix.Router.route_info(TuistWeb.Router, "GET", "/api/internal/runners/cache-volumes/masters", "localhost")

    stub_agent("linux-01")

    expect(VolumePrefetch, :for_node, fn "linux-01", :linux ->
      [
        %{
          kind: "custom",
          id: "use",
          account_id: 42,
          scope: "scope",
          generation: 2,
          image_digest: "d",
          content_digest: "c",
          volume_bytes: 20_000_000_000,
          head_size_bytes: 1_000_000_000,
          reason: "prewarm",
          extra: "dropped"
        },
        %{
          kind: "checkout",
          id: "checkout-use",
          account_id: 42,
          scope: "checkout-scope",
          generation: 1,
          image_digest: "d",
          content_digest: "c",
          volume_bytes: 20_000_000_000,
          head_size_bytes: nil,
          reason: "recent",
          checkout_generation: 3,
          clone_url: "https://github.com/org/repo",
          default_branch: "main",
          uid: 1000,
          volume_key: "key"
        },
        %{kind: "image", image: "ghcr.io/acme/a@sha256:abc", reason: "recent"}
      ]
    end)

    result = Controller.masters(conn(), %{"node_name" => "linux-01"})
    assert result.status == 200
    assert get_resp_header(result, "cache-control") == ["no-store"]

    assert JSON.decode!(result.resp_body) == %{
             "masters" => [
               %{
                 "kind" => "custom",
                 "id" => "use",
                 "account_id" => 42,
                 "scope" => "scope",
                 "generation" => 2,
                 "image_digest" => "d",
                 "content_digest" => "c",
                 "volume_bytes" => 20_000_000_000,
                 "head_size_bytes" => 1_000_000_000,
                 "reason" => "prewarm"
               },
               %{
                 "kind" => "checkout",
                 "id" => "checkout-use",
                 "account_id" => 42,
                 "scope" => "checkout-scope",
                 "generation" => 1,
                 "image_digest" => "d",
                 "content_digest" => "c",
                 "volume_bytes" => 20_000_000_000,
                 "head_size_bytes" => nil,
                 "reason" => "recent",
                 "checkout_generation" => 3,
                 "clone_url" => "https://github.com/org/repo",
                 "default_branch" => "main",
                 "uid" => 1000,
                 "volume_key" => "key"
               },
               %{"kind" => "image", "image" => "ghcr.io/acme/a@sha256:abc", "reason" => "recent"}
             ]
           }

    assert Controller.masters(conn(), %{}).status == 400
  end

  test "only the storage agent can list HEADs to prefetch" do
    stub_review("system:serviceaccount:#{Environment.runners_namespace()}:runner-job", "node")

    reject(&VolumePrefetch.for_node/2)
    assert Controller.masters(conn(), %{"node_name" => "linux-01"}).status == 403
  end

  describe "execution tokens" do
    test "only the storage agent can present a job's token" do
      stub_review("system:serviceaccount:#{Environment.runners_namespace()}:runner-job", "node")

      reject(&ExecutionTokens.prove/1)
      assert Controller.execution(conn(), %{"node_name" => "node", "token" => "jwt"}).status == 403
    end

    test "answers 200 when the token binds or is logged, and 403 when it is rejected" do
      stub_agent()

      expect(ExecutionTokens, :prove, fn %{"token" => "jwt"} -> :ok end)
      assert Controller.execution(conn(), %{"node_name" => "node", "token" => "jwt"}).status == 200

      expect(ExecutionTokens, :prove, fn _ -> {:error, :unverified} end)
      assert Controller.execution(conn(), %{"node_name" => "node", "token" => "jwt"}).status == 403
    end

    test "is routed under the internal cache volume endpoints" do
      assert %{plug: Controller, plug_opts: :execution} =
               Phoenix.Router.route_info(
                 TuistWeb.Router,
                 "POST",
                 "/api/internal/runners/cache-volumes/execution",
                 "localhost"
               )
    end
  end

  describe "Docker data roots" do
    setup do
      stub_agent()
      :ok
    end

    test "are served only to the storage agent" do
      for {path, action} <- [{"/docker", :docker}, {"/docker-seen", :docker_seen}] do
        assert %{plug: Controller, plug_opts: ^action} =
                 Phoenix.Router.route_info(
                   TuistWeb.Router,
                   "POST",
                   "/api/internal/runners/cache-volumes" <> path,
                   "localhost"
                 )
      end

      stub_review("system:serviceaccount:#{Environment.runners_namespace()}:runner-job", "node")

      assert Controller.docker(conn(), %{"node_name" => "node"}).status == 403
    end

    test "answer 404 for a repository not yet seen using Docker" do
      expect(CacheVolumes, :allocate_docker, fn _ -> {:error, :unseen} end)
      result = Controller.docker(conn(), %{"node_name" => "node"})
      assert result.status == 404
      assert JSON.decode!(result.resp_body) == %{"error" => "unseen"}
    end

    test "answer 425 while the executed job is pending" do
      expect(CacheVolumes, :allocate_docker, fn _ -> {:error, :pending} end)
      assert Controller.docker(conn(), %{"node_name" => "node"}).status == 425
    end

    test "acknowledge a recorded use of Docker with no content" do
      expect(CacheVolumes, :mark_docker_seen, fn _ -> :ok end)
      assert Controller.docker_seen(conn(), %{"node_name" => "node"}).status == 204

      expect(CacheVolumes, :mark_docker_seen, fn _ -> {:error, :unavailable} end)
      assert Controller.docker_seen(conn(), %{"node_name" => "node"}).status == 403
    end
  end

  describe "actions cache" do
    setup do
      stub_agent()
      :ok
    end

    test "answers whether a job uses the cache, a lookup, a pending job, a taken key, an upload and a commit" do
      expect(ActionsCache, :enabled, fn _ -> {:ok, false} end)

      assert %{status: 200, resp_body: ~s({"enabled":false})} =
               Controller.actions_cache_enabled(conn(), %{"node_name" => "node"})

      expect(ActionsCache, :lookup, fn _ -> {:ok, nil} end)

      assert %{status: 200, resp_body: ~s({"entry":null})} =
               Controller.actions_cache_lookup(conn(), %{"node_name" => "node"})

      expect(ActionsCache, :lookup, fn _ -> {:error, :pending} end)
      assert Controller.actions_cache_lookup(conn(), %{"node_name" => "node"}).status == 425

      expect(ActionsCache, :reserve, fn _ -> {:error, :conflict} end)
      assert Controller.actions_cache_reserve(conn(), %{"node_name" => "node"}).status == 409

      expect(ActionsCache, :upload, fn _ -> {:ok, %{upload_url: "https://store/object", checksum: "c2hh"}} end)
      upload = Controller.actions_cache_upload(conn(), %{"node_name" => "node"})
      assert upload.status == 200
      assert JSON.decode!(upload.resp_body) == %{"upload_url" => "https://store/object", "checksum" => "c2hh"}

      expect(ActionsCache, :commit, fn _ -> :ok end)
      assert Controller.actions_cache_commit(conn(), %{"node_name" => "node"}).status == 204

      expect(ActionsCache, :commit, fn _ -> {:error, :not_found} end)
      assert Controller.actions_cache_commit(conn(), %{"node_name" => "node"}).status == 404
    end

    test "refuses workflow credentials" do
      stub_review("system:serviceaccount:#{Environment.runners_namespace()}:runner-job", "node")

      reject(&ActionsCache.lookup/1)
      assert Controller.actions_cache_lookup(conn(), %{"node_name" => "node"}).status == 403
    end
  end
end
