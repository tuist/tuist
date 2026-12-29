defmodule Tuist.Kubernetes.ClientTest do
  use ExUnit.Case, async: true
  use Mimic

  alias Tuist.Kubernetes.Client

  setup :set_mimic_from_context

  defmodule Env do
    @moduledoc false
    def get_env("KUBERNETES_SERVICE_HOST"), do: "kubernetes.default.svc"
    def get_env("KUBERNETES_SERVICE_PORT"), do: "443"
  end

  describe "apply/2" do
    @tag :tmp_dir
    test "uses server-side apply with the in-cluster service account", %{tmp_dir: tmp_dir} do
      token_path = Path.join(tmp_dir, "token")
      ca_path = Path.join(tmp_dir, "ca.crt")
      File.write!(token_path, "test-token\n")
      File.write!(ca_path, "test-ca")

      expect(Req, :request, fn opts ->
        assert opts[:method] == :patch

        assert opts[:url] ==
                 "https://kubernetes.default.svc:443/apis/kura.tuist.dev/v1alpha1/namespaces/kura/kurainstances/kura-tuist-eu-west-1"

        assert opts[:params] == %{"fieldManager" => "tuist-server", "force" => "true"}
        assert {"authorization", "Bearer test-token"} in opts[:headers]
        assert {"content-type", "application/apply-patch+yaml"} in opts[:headers]
        assert opts[:connect_options] == [transport_opts: [cacertfile: ca_path]]
        assert opts[:body] =~ "kind: KuraInstance"

        {:ok, %Req.Response{status: 200, body: %{"metadata" => %{"name" => "kura-tuist-eu-west-1"}}}}
      end)

      assert {:ok, %{"metadata" => %{"name" => "kura-tuist-eu-west-1"}}} =
               Client.apply(
                 %{
                   "apiVersion" => "kura.tuist.dev/v1alpha1",
                   "kind" => "KuraInstance",
                   "metadata" => %{"namespace" => "kura", "name" => "kura-tuist-eu-west-1"},
                   "spec" => %{"image" => "ghcr.io/tuist/kura:0.5.2"}
                 },
                 env: Env,
                 token_path: token_path,
                 ca_path: ca_path
               )
    end

    @tag :tmp_dir
    test "applies a core/v1 Secret at the core API path", %{tmp_dir: tmp_dir} do
      token_path = Path.join(tmp_dir, "token")
      ca_path = Path.join(tmp_dir, "ca.crt")
      File.write!(token_path, "test-token\n")
      File.write!(ca_path, "test-ca")

      expect(Req, :request, fn opts ->
        assert opts[:method] == :patch

        assert opts[:url] ==
                 "https://kubernetes.default.svc:443/api/v1/namespaces/kura/secrets/kura-tuist-eu-west-1-mesh-peer-tls"

        assert opts[:body] =~ "kind: Secret"

        {:ok, %Req.Response{status: 200, body: %{"metadata" => %{"name" => "kura-tuist-eu-west-1-mesh-peer-tls"}}}}
      end)

      assert {:ok, _} =
               Client.apply(
                 %{
                   "apiVersion" => "v1",
                   "kind" => "Secret",
                   "type" => "Opaque",
                   "metadata" => %{"namespace" => "kura", "name" => "kura-tuist-eu-west-1-mesh-peer-tls"},
                   "stringData" => %{"ca.pem" => "x"}
                 },
                 env: Env,
                 token_path: token_path,
                 ca_path: ca_path
               )
    end

    test "can use a token-based explicit kubeconfig" do
      kubeconfig = kubeconfig(%{token: "region-token"})

      expect(Req, :request, fn opts ->
        assert opts[:method] == :patch

        assert opts[:url] ==
                 "https://kubernetes.us-east.example.com/apis/kura.tuist.dev/v1alpha1/namespaces/kura/kurainstances/kura-tuist-us-east-1"

        assert {"authorization", "Bearer region-token"} in opts[:headers]

        transport_opts = opts[:connect_options][:transport_opts]
        ca_path = Keyword.fetch!(transport_opts, :cacertfile)
        assert File.read!(ca_path) == "test-ca"

        {:ok, %Req.Response{status: 200, body: %{"metadata" => %{"name" => "kura-tuist-us-east-1"}}}}
      end)

      assert {:ok, %{"metadata" => %{"name" => "kura-tuist-us-east-1"}}} =
               Client.apply(
                 %{
                   "apiVersion" => "kura.tuist.dev/v1alpha1",
                   "kind" => "KuraInstance",
                   "metadata" => %{"namespace" => "kura", "name" => "kura-tuist-us-east-1"},
                   "spec" => %{"image" => "ghcr.io/tuist/kura:0.5.2"}
                 },
                 mode: :kubeconfig,
                 kubeconfig: kubeconfig
               )
    end

    test "can select an explicit kubeconfig context" do
      kubeconfig =
        """
        apiVersion: v1
        current-context: default
        clusters:
          - name: default
            cluster:
              server: https://kubernetes.default.example.com
          - name: kind-kura-dev-0
            cluster:
              server: https://kubernetes.kind.example.com
        contexts:
          - name: default
            context:
              cluster: default
              user: default
          - name: kind-kura-dev-0
            context:
              cluster: kind-kura-dev-0
              user: tuist
        users:
          - name: default
            user:
              token: default-token
          - name: tuist
            user:
              token: kind-token
        """

      expect(Req, :request, fn opts ->
        assert opts[:method] == :patch

        assert opts[:url] ==
                 "https://kubernetes.kind.example.com/apis/kura.tuist.dev/v1alpha1/namespaces/kura/kurainstances/kura-tuist-local-controller"

        assert {"authorization", "Bearer kind-token"} in opts[:headers]

        {:ok, %Req.Response{status: 200, body: %{"metadata" => %{"name" => "kura-tuist-local-controller"}}}}
      end)

      assert {:ok, %{"metadata" => %{"name" => "kura-tuist-local-controller"}}} =
               Client.apply(
                 %{
                   "apiVersion" => "kura.tuist.dev/v1alpha1",
                   "kind" => "KuraInstance",
                   "metadata" => %{"namespace" => "kura", "name" => "kura-tuist-local-controller"},
                   "spec" => %{"image" => "ghcr.io/tuist/kura:0.5.2"}
                 },
                 mode: :kubeconfig,
                 kubeconfig: kubeconfig,
                 context: "kind-kura-dev-0"
               )
    end

    test "can use a client-certificate explicit kubeconfig" do
      kubeconfig = kubeconfig(%{client_certificate: "test-cert", client_key: "test-key"})

      expect(Req, :request, fn opts ->
        refute Enum.any?(opts[:headers], fn {key, _value} -> key == "authorization" end)

        transport_opts = opts[:connect_options][:transport_opts]
        assert File.read!(Keyword.fetch!(transport_opts, :cacertfile)) == "test-ca"
        assert File.read!(Keyword.fetch!(transport_opts, :certfile)) == "test-cert"
        assert File.read!(Keyword.fetch!(transport_opts, :keyfile)) == "test-key"

        {:ok, %Req.Response{status: 200, body: %{"metadata" => %{"name" => "kura-tuist-us-east-1"}}}}
      end)

      assert {:ok, %{"metadata" => %{"name" => "kura-tuist-us-east-1"}}} =
               Client.apply(
                 %{
                   "apiVersion" => "kura.tuist.dev/v1alpha1",
                   "kind" => "KuraInstance",
                   "metadata" => %{"namespace" => "kura", "name" => "kura-tuist-us-east-1"},
                   "spec" => %{"image" => "ghcr.io/tuist/kura:0.5.2"}
                 },
                 mode: :kubeconfig,
                 kubeconfig: kubeconfig
               )
    end
  end

  describe "generic verbs" do
    @tag :tmp_dir
    test "supports get, replace, patch, and delete over the in-cluster client", %{tmp_dir: tmp_dir} do
      token_path = Path.join(tmp_dir, "token")
      ca_path = Path.join(tmp_dir, "ca.crt")
      File.write!(token_path, "test-token\n")
      File.write!(ca_path, "test-ca")

      opts = [env: Env, token_path: token_path, ca_path: ca_path]

      expect(Req, :request, 4, fn request_opts ->
        assert request_opts[:url] == "https://kubernetes.default.svc:443/apis/example.test/v1/namespaces/kura/widgets/one"
        assert {"authorization", "Bearer test-token"} in request_opts[:headers]

        case request_opts[:method] do
          :get ->
            {:ok, %Req.Response{status: 200, body: %{"metadata" => %{"name" => "one"}}}}

          :put ->
            assert {"content-type", "application/json"} in request_opts[:headers]
            assert JSON.decode!(request_opts[:body]) == %{"spec" => %{"image" => "ghcr.io/tuist/kura:0.5.2"}}
            {:ok, %Req.Response{status: 200, body: %{"metadata" => %{"name" => "one"}}}}

          :patch ->
            assert {"content-type", "application/json-patch+json"} in request_opts[:headers]

            assert JSON.decode!(request_opts[:body]) == [
                     %{"op" => "replace", "path" => "/spec/image", "value" => "ghcr.io/tuist/kura:0.5.3"}
                   ]

            {:ok, %Req.Response{status: 200, body: %{"metadata" => %{"name" => "one"}}}}

          :delete ->
            {:ok, %Req.Response{status: 200, body: %{}}}
        end
      end)

      path = "/apis/example.test/v1/namespaces/kura/widgets/one"

      assert {:ok, %{"metadata" => %{"name" => "one"}}} = Client.get(path, opts)

      assert {:ok, %{"metadata" => %{"name" => "one"}}} =
               Client.replace(path, %{"spec" => %{"image" => "ghcr.io/tuist/kura:0.5.2"}}, opts)

      assert {:ok, %{"metadata" => %{"name" => "one"}}} =
               Client.patch(
                 path,
                 [%{"op" => "replace", "path" => "/spec/image", "value" => "ghcr.io/tuist/kura:0.5.3"}],
                 opts
               )

      assert :ok = Client.delete(path, opts)
    end

    @tag :tmp_dir
    test "get bounds the read when the caller passes a timeout", %{tmp_dir: tmp_dir} do
      token_path = Path.join(tmp_dir, "token")
      ca_path = Path.join(tmp_dir, "ca.crt")
      File.write!(token_path, "test-token\n")
      File.write!(ca_path, "test-ca")

      expect(Req, :request, fn request_opts ->
        assert request_opts[:receive_timeout] == 3_000
        assert request_opts[:retry] == false
        {:ok, %Req.Response{status: 200, body: %{}}}
      end)

      assert {:ok, %{}} =
               Client.get("/apis/example.test/v1/namespaces/kura/widgets/one",
                 env: Env,
                 token_path: token_path,
                 ca_path: ca_path,
                 timeout: 3_000
               )
    end

    test "patch bounds stable-intent writes and disables transport retries" do
      expect(Req, :request, fn opts ->
        assert opts[:method] == :patch
        assert opts[:receive_timeout] == 3_000
        assert opts[:retry] == false
        {:ok, %Req.Response{status: 200, body: %{}}}
      end)

      assert {:ok, %{}} =
               Client.patch("/apis/example.test/v1/widgets/one", [],
                 mode: :kubeconfig,
                 kubeconfig: kubeconfig(%{token: "region-token"}),
                 timeout: 3_000
               )
    end

    @tag :tmp_dir
    test "get leaves Req's defaults alone when no timeout is given", %{tmp_dir: tmp_dir} do
      token_path = Path.join(tmp_dir, "token")
      ca_path = Path.join(tmp_dir, "ca.crt")
      File.write!(token_path, "test-token\n")
      File.write!(ca_path, "test-ca")

      expect(Req, :request, fn request_opts ->
        refute Keyword.has_key?(request_opts, :receive_timeout)
        refute Keyword.has_key?(request_opts, :retry)
        {:ok, %Req.Response{status: 200, body: %{}}}
      end)

      assert {:ok, %{}} =
               Client.get("/apis/example.test/v1/namespaces/kura/widgets/one",
                 env: Env,
                 token_path: token_path,
                 ca_path: ca_path
               )
    end
  end

  describe "delete_runner/3" do
    @tag :tmp_dir
    test "deletes the Pod and its same-named ServiceAccount", %{tmp_dir: tmp_dir} do
      opts = in_cluster_opts(tmp_dir)

      expect(Req, :request, 2, fn request_opts ->
        assert request_opts[:method] == :delete

        cond do
          String.ends_with?(request_opts[:url], "/api/v1/namespaces/tuist-runners/pods/runner-x") ->
            {:ok, %Req.Response{status: 200, body: %{}}}

          String.ends_with?(request_opts[:url], "/api/v1/namespaces/tuist-runners/serviceaccounts/runner-x") ->
            {:ok, %Req.Response{status: 200, body: %{}}}
        end
      end)

      assert :ok = Client.delete_runner("tuist-runners", "runner-x", opts)
    end

    @tag :tmp_dir
    test "is idempotent — a 404 on either resource (already gone) counts as success", %{tmp_dir: tmp_dir} do
      opts = in_cluster_opts(tmp_dir)

      expect(Req, :request, 2, fn _request_opts ->
        {:ok, %Req.Response{status: 404, body: %{}}}
      end)

      assert :ok = Client.delete_runner("tuist-runners", "runner-x", opts)
    end

    @tag :tmp_dir
    test "surfaces an error when a delete fails for a non-404 reason", %{tmp_dir: tmp_dir} do
      opts = in_cluster_opts(tmp_dir)

      expect(Req, :request, 2, fn request_opts ->
        if String.contains?(request_opts[:url], "/serviceaccounts/") do
          {:ok, %Req.Response{status: 500, body: "boom"}}
        else
          {:ok, %Req.Response{status: 200, body: %{}}}
        end
      end)

      assert {:error, _} = Client.delete_runner("tuist-runners", "runner-x", opts)
    end
  end

  describe "create_sandbox_node_token_review/2" do
    @tag :tmp_dir
    test "returns the node the token's pod is bound to", %{tmp_dir: tmp_dir} do
      opts = in_cluster_opts(tmp_dir)

      expect(Req, :request, fn request_opts ->
        assert JSON.decode!(request_opts[:body])["spec"]["audiences"] == ["tuist-sandboxes"]

        {:ok,
         %Req.Response{
           status: 201,
           body: %{
             "status" => %{
               "authenticated" => true,
               "audiences" => ["tuist-sandboxes"],
               "user" => %{
                 "username" => "system:serviceaccount:tuist-sandboxes:tuist-tuist-sandboxd",
                 "uid" => "uid-2",
                 "extra" => %{
                   "authentication.kubernetes.io/node-name" => ["node-a"],
                   "authentication.kubernetes.io/node-uid" => ["node-uid"],
                   "authentication.kubernetes.io/pod-name" => ["control"],
                   "authentication.kubernetes.io/pod-uid" => ["pod-uid"]
                 }
               }
             }
           }
         }}
      end)

      assert {:ok,
              %{
                namespace: "tuist-sandboxes",
                name: "tuist-tuist-sandboxd",
                node_name: "node-a",
                node_uid: "node-uid",
                pod_name: "control",
                pod_uid: "pod-uid"
              }} =
               Client.create_sandbox_node_token_review("node-token", opts)
    end
  end

  describe "resize_sandbox_daemon_memory/4" do
    @tag :tmp_dir
    test "patches the daemon container's memory request and limit through the resize subresource", %{
      tmp_dir: tmp_dir
    } do
      opts = in_cluster_opts(tmp_dir)

      expect(Req, :request, fn request_opts ->
        assert request_opts[:method] == :get

        assert request_opts[:url] ==
                 "https://kubernetes.default.svc:443/api/v1/namespaces/tuist-sandboxes/pods/sandboxd-abc"

        assert request_opts[:retry] == false
        {:ok, %Req.Response{status: 200, body: %{"metadata" => %{"resourceVersion" => "42", "uid" => "pod-uid"}}}}
      end)

      expect(Req, :request, fn request_opts ->
        assert request_opts[:method] == :patch
        assert request_opts[:retry] == false

        assert request_opts[:url] ==
                 "https://kubernetes.default.svc:443/api/v1/namespaces/tuist-sandboxes/pods/sandboxd-abc/resize"

        assert {"content-type", "application/strategic-merge-patch+json"} in request_opts[:headers]

        assert JSON.decode!(request_opts[:body]) == %{
                 "metadata" => %{"resourceVersion" => "42", "uid" => "pod-uid"},
                 "spec" => %{
                   "containers" => [
                     %{
                       "name" => "sandboxd",
                       "resources" => %{
                         "requests" => %{"memory" => "12884901888"},
                         "limits" => %{"memory" => "12884901888"}
                       }
                     }
                   ]
                 }
               }

        {:ok, %Req.Response{status: 200, body: %{"metadata" => %{"name" => "sandboxd-abc"}}}}
      end)

      assert {:ok, %{"metadata" => %{"name" => "sandboxd-abc"}}} =
               Client.resize_sandbox_daemon_memory("tuist-sandboxes", "sandboxd-abc", 12_884_901_888, opts)
    end

    @tag :tmp_dir
    test "rereads the Pod and patches again while its status keeps moving its version", %{tmp_dir: tmp_dir} do
      opts = in_cluster_opts(tmp_dir)
      {:ok, versions} = Agent.start_link(fn -> ["40", "41", "42"] end)

      expect(Req, :request, 6, fn request_opts ->
        case request_opts[:method] do
          :get ->
            version = Agent.get_and_update(versions, fn [version | rest] -> {version, rest} end)
            {:ok, %Req.Response{status: 200, body: %{"metadata" => %{"resourceVersion" => version, "uid" => "pod-uid"}}}}

          :patch ->
            case JSON.decode!(request_opts[:body]) do
              %{"metadata" => %{"resourceVersion" => v}} when v in ["40", "41"] ->
                {:ok, %Req.Response{status: 409, body: %{"code" => 409}}}

              %{"metadata" => %{"resourceVersion" => "42"}} ->
                {:ok, %Req.Response{status: 200, body: %{}}}
            end
        end
      end)

      assert {:ok, %{}} = Client.resize_sandbox_daemon_memory("tuist-sandboxes", "sandboxd-abc", 2_147_483_648, opts)
    end

    @tag :tmp_dir
    test "writes nothing when the Pod already asks for the size", %{tmp_dir: tmp_dir} do
      opts = in_cluster_opts(tmp_dir)

      pod = %{
        "metadata" => %{"resourceVersion" => "7", "uid" => "pod-uid"},
        "spec" => %{
          "containers" => [
            %{
              "name" => "sandboxd",
              "resources" => %{
                "requests" => %{"cpu" => "2", "memory" => "2147483648"},
                "limits" => %{"memory" => "2147483648"}
              }
            }
          ]
        }
      }

      expect(Req, :request, fn request_opts ->
        assert request_opts[:method] == :get
        {:ok, %Req.Response{status: 200, body: pod}}
      end)

      assert {:ok, ^pod} = Client.resize_sandbox_daemon_memory("tuist-sandboxes", "sandboxd-abc", 2_147_483_648, opts)
    end

    @tag :tmp_dir
    test "asks for the allocated CPU when the kubelet deferred a CPU raise, even at the size asked for", %{
      tmp_dir: tmp_dir
    } do
      opts = in_cluster_opts(tmp_dir)

      # The growth to 25 GiB is already asked for, deferred behind the raise
      # from 2250m to 4250m.
      pod = %{
        "metadata" => %{"resourceVersion" => "7", "uid" => "pod-uid"},
        "spec" => %{
          "containers" => [
            %{"name" => "sandboxd", "resources" => %{"requests" => %{"cpu" => "100m"}}},
            %{
              "name" => "vmm",
              "resources" => %{
                "requests" => %{"cpu" => "4250m", "memory" => "26843545600"},
                "limits" => %{"memory" => "26843545600"}
              }
            }
          ]
        },
        "status" => %{"containerStatuses" => [%{"name" => "vmm", "allocatedResources" => %{"cpu" => "2250m"}}]}
      }

      expect(Req, :request, 2, fn request_opts ->
        case request_opts[:method] do
          :get ->
            {:ok, %Req.Response{status: 200, body: pod}}

          :patch ->
            assert %{"spec" => %{"containers" => [%{"name" => "vmm", "resources" => resources}]}} =
                     JSON.decode!(request_opts[:body])

            assert resources == %{
                     "requests" => %{"memory" => "26843545600", "cpu" => "2250m"},
                     "limits" => %{"memory" => "26843545600"}
                   }

            {:ok, %Req.Response{status: 200, body: pod}}
        end
      end)

      assert {:ok, _pod} = Client.resize_sandbox_daemon_memory("tuist-sandboxes", "sandboxd-abc", 26_843_545_600, opts)
    end
  end

  describe "watch_pod/6" do
    @tag :tmp_dir
    test "follows events split across chunks until the callback settles", %{tmp_dir: tmp_dir} do
      opts = in_cluster_opts(tmp_dir)

      waiting = JSON.encode!(%{"type" => "MODIFIED", "object" => %{"status" => %{"phase" => "waiting"}}})
      applied = JSON.encode!(%{"type" => "MODIFIED", "object" => %{"status" => %{"phase" => "applied"}}})
      {head, tail} = String.split_at(applied <> "\n", 20)

      expect(Req, :request, fn request_opts ->
        assert request_opts[:url] == "https://kubernetes.default.svc:443/api/v1/namespaces/tuist-sandboxes/pods"
        assert request_opts[:retry] == false
        assert request_opts[:receive_timeout] == 1_500

        assert request_opts[:params] == %{
                 "watch" => "1",
                 "fieldSelector" => "metadata.name=sandboxd-abc",
                 "resourceVersion" => "41",
                 "timeoutSeconds" => "2"
               }

        into = request_opts[:into]
        response = %Req.Response{status: 200}

        {:cont, {request, response}} = into.({:data, waiting <> "\n" <> head}, {%Req.Request{}, response})
        {:halt, {_request, response}} = into.({:data, tail}, {request, response})
        {:ok, response}
      end)

      settle = fn
        %{"status" => %{"phase" => "applied"}} -> {:halt, :applied}
        _pod -> :cont
      end

      assert Client.watch_pod("tuist-sandboxes", "sandboxd-abc", "41", 1_500, settle, opts) == {:ok, :applied}
    end

    @tag :tmp_dir
    test "answers :expired for a version the API server no longer keeps", %{tmp_dir: tmp_dir} do
      opts = in_cluster_opts(tmp_dir)
      gone = JSON.encode!(%{"type" => "ERROR", "object" => %{"kind" => "Status", "code" => 410}})

      expect(Req, :request, fn request_opts ->
        {:halt, {_request, response}} =
          request_opts[:into].({:data, gone <> "\n"}, {%Req.Request{}, %Req.Response{status: 200}})

        {:ok, response}
      end)

      assert Client.watch_pod("tuist-sandboxes", "sandboxd-abc", "41", 1_000, fn _pod -> :cont end, opts) ==
               {:error, :expired}
    end
  end

  describe "resize_sandbox_daemon_memory/4 with a vmm container" do
    @tag :tmp_dir
    test "resizes the vmm container, which holds the VMs, instead of sandboxd", %{tmp_dir: tmp_dir} do
      opts = in_cluster_opts(tmp_dir)

      pod = %{
        "metadata" => %{"resourceVersion" => "7", "uid" => "pod-uid"},
        "spec" => %{"containers" => [%{"name" => "sandboxd"}, %{"name" => "vmm"}]}
      }

      expect(Req, :request, 2, fn request_opts ->
        case request_opts[:method] do
          :get ->
            {:ok, %Req.Response{status: 200, body: pod}}

          :patch ->
            assert %{"spec" => %{"containers" => [%{"name" => "vmm", "resources" => resources}]}} =
                     JSON.decode!(request_opts[:body])

            assert resources == %{"requests" => %{"memory" => "2147483648"}, "limits" => %{"memory" => "2147483648"}}
            {:ok, %Req.Response{status: 200, body: pod}}
        end
      end)

      assert {:ok, _pod} = Client.resize_sandbox_daemon_memory("tuist-sandboxes", "sandboxd-abc", 2_147_483_648, opts)
    end
  end

  describe "resize_sandbox_daemon_cpu/4" do
    @tag :tmp_dir
    test "patches only the CPU request, fenced at the version it read, and skips an unchanged one", %{
      tmp_dir: tmp_dir
    } do
      opts = in_cluster_opts(tmp_dir)

      pod = %{
        "metadata" => %{"resourceVersion" => "42", "uid" => "pod-uid"},
        "spec" => %{
          "containers" => [
            %{"name" => "sidecar", "resources" => %{"requests" => %{"cpu" => "4"}}},
            %{"name" => "sandboxd", "resources" => %{"requests" => %{"cpu" => "1500m", "memory" => "1Gi"}}}
          ]
        }
      }

      expect(Req, :request, 3, fn request_opts ->
        assert request_opts[:retry] == false

        case request_opts[:method] do
          :get ->
            {:ok, %Req.Response{status: 200, body: pod}}

          :patch ->
            assert request_opts[:url] ==
                     "https://kubernetes.default.svc:443/api/v1/namespaces/tuist-sandboxes/pods/sandboxd-abc/resize"

            assert JSON.decode!(request_opts[:body]) == %{
                     "metadata" => %{"resourceVersion" => "42", "uid" => "pod-uid"},
                     "spec" => %{
                       "containers" => [%{"name" => "sandboxd", "resources" => %{"requests" => %{"cpu" => "2250m"}}}]
                     }
                   }

            {:ok, %Req.Response{status: 200, body: pod}}
        end
      end)

      assert {:ok, 2250, false} =
               Client.resize_sandbox_daemon_cpu("tuist-sandboxes", "sandboxd-abc", &(&1 + 750), opts)

      assert {:ok, 1500, true} = Client.resize_sandbox_daemon_cpu("tuist-sandboxes", "sandboxd-abc", & &1, opts)
    end

    @tag :tmp_dir
    test "sizes a request from what the kubelet allocated while a growth is deferred", %{tmp_dir: tmp_dir} do
      opts = in_cluster_opts(tmp_dir)

      pod = %{
        "metadata" => %{"resourceVersion" => "42", "uid" => "pod-uid"},
        "spec" => %{"containers" => [%{"name" => "sandboxd", "resources" => %{"requests" => %{"cpu" => "4250m"}}}]},
        "status" => %{"containerStatuses" => [%{"name" => "sandboxd", "allocatedResources" => %{"cpu" => "250m"}}]}
      }

      expect(Req, :request, 3, fn request_opts ->
        case request_opts[:method] do
          :get ->
            {:ok, %Req.Response{status: 200, body: pod}}

          :patch ->
            assert %{"spec" => %{"containers" => [%{"resources" => %{"requests" => %{"cpu" => "1250m"}}}]}} =
                     JSON.decode!(request_opts[:body])

            {:ok, %Req.Response{status: 200, body: pod}}
        end
      end)

      # The growth to 4250m no longer fits: lowering it to 1250m patches.
      assert {:ok, 1250, false} =
               Client.resize_sandbox_daemon_cpu("tuist-sandboxes", "sandboxd-abc", &(&1 + 1000), opts)

      # Still asking for 4250m is pending, not applied.
      assert {:ok, 4250, false} =
               Client.resize_sandbox_daemon_cpu("tuist-sandboxes", "sandboxd-abc", fn _ -> 4250 end, opts)
    end
  end

  describe "create_token_review/2" do
    @tag :tmp_dir
    test "returns the SA principal when the token is authenticated and audience-bound", %{tmp_dir: tmp_dir} do
      opts = in_cluster_opts(tmp_dir)

      expect(Req, :request, fn request_opts ->
        assert request_opts[:method] == :post

        assert request_opts[:url] ==
                 "https://kubernetes.default.svc:443/apis/authentication.k8s.io/v1/tokenreviews"

        body = JSON.decode!(request_opts[:body])
        assert body["spec"]["audiences"] == ["tuist-runners-dispatch"]
        assert body["spec"]["token"] == "runner-token"

        {:ok,
         %Req.Response{
           status: 201,
           body: %{
             "status" => %{
               "authenticated" => true,
               "audiences" => ["tuist-runners-dispatch"],
               "user" => %{
                 "username" => "system:serviceaccount:tuist-runners:tuist-runner-pool-default-runner-abc",
                 "uid" => "uid-1"
               }
             }
           }
         }}
      end)

      assert {:ok, %{namespace: "tuist-runners", name: "tuist-runner-pool-default-runner-abc", uid: "uid-1"}} =
               Client.create_token_review("runner-token", opts)
    end

    @tag :tmp_dir
    test "returns :unauthenticated when the apiserver rejects the token", %{tmp_dir: tmp_dir} do
      opts = in_cluster_opts(tmp_dir)

      expect(Req, :request, fn _opts ->
        {:ok, %Req.Response{status: 201, body: %{"status" => %{"authenticated" => false}}}}
      end)

      assert {:error, :unauthenticated} = Client.create_token_review("runner-token", opts)
    end

    @tag :tmp_dir
    test "returns :unauthenticated when the token validation errors out (e.g. expired SA token)", %{tmp_dir: tmp_dir} do
      # Reproduces the apiserver response when a projected SA token
      # outlives its TTL: `status` carries an `error` field with no
      # `authenticated` key. tart-kubelet mints the dispatch-audience
      # token once at VM boot and doesn't rotate; warm-pool Pods that
      # sit idle past the TTL hit this path on their next poll.
      opts = in_cluster_opts(tmp_dir)

      expect(Req, :request, fn _opts ->
        {:ok,
         %Req.Response{
           status: 201,
           body: %{
             "status" => %{
               "error" => "[invalid bearer token, service account token has expired]",
               "user" => %{}
             }
           }
         }}
      end)

      assert {:error, :unauthenticated} = Client.create_token_review("expired-token", opts)
    end
  end

  describe "create_bound_token_review/3" do
    @tag :tmp_dir
    test "returns the user with its extra fields when the token claims the audience", %{tmp_dir: tmp_dir} do
      opts = in_cluster_opts(tmp_dir)

      expect(Req, :request, fn request_opts ->
        assert request_opts[:method] == :post

        assert request_opts[:url] ==
                 "https://kubernetes.default.svc:443/apis/authentication.k8s.io/v1/tokenreviews"

        body = JSON.decode!(request_opts[:body])
        assert body["spec"] == %{"token" => "node-token", "audiences" => ["kura-volume-keys.tuist.dev"]}

        {:ok,
         %Req.Response{
           status: 201,
           body: %{
             "status" => %{
               "authenticated" => true,
               "audiences" => ["kura-volume-keys.tuist.dev"],
               "user" => %{
                 "username" => "system:serviceaccount:kura-volumes:kura-volumes-csi-node",
                 "uid" => "uid-1",
                 "extra" => %{"authentication.kubernetes.io/node-name" => ["node-a"]}
               }
             }
           }
         }}
      end)

      assert Client.create_bound_token_review("node-token", "kura-volume-keys.tuist.dev", opts) ==
               {:ok,
                %{
                  username: "system:serviceaccount:kura-volumes:kura-volumes-csi-node",
                  uid: "uid-1",
                  extra: %{"authentication.kubernetes.io/node-name" => ["node-a"]}
                }}
    end

    @tag :tmp_dir
    test "reviews a token for the apiserver's own audiences when given none", %{tmp_dir: tmp_dir} do
      expect(Req, :request, fn request_opts ->
        assert JSON.decode!(request_opts[:body])["spec"] == %{"token" => "pod-token", "audiences" => []}

        {:ok,
         %Req.Response{
           status: 201,
           body: %{
             "status" => %{
               "authenticated" => true,
               "audiences" => ["https://kubernetes.default.svc"],
               "user" => %{
                 "username" => "system:serviceaccount:a:b",
                 "extra" => %{"authentication.kubernetes.io/node-name" => ["node-a"]}
               }
             }
           }
         }}
      end)

      assert {:ok,
              %{username: "system:serviceaccount:a:b", extra: %{"authentication.kubernetes.io/node-name" => ["node-a"]}}} =
               Client.create_bound_token_review("pod-token", nil, in_cluster_opts(tmp_dir))
    end

    @tag :tmp_dir
    test "is unauthenticated when the token is rejected or validated for another audience", %{tmp_dir: tmp_dir} do
      opts = in_cluster_opts(tmp_dir)

      for status <- [
            %{"authenticated" => false},
            %{"error" => "service account token has expired"},
            %{"authenticated" => true, "audiences" => ["other"], "user" => %{"username" => "system:node:a"}}
          ] do
        expect(Req, :request, fn _opts -> {:ok, %Req.Response{status: 201, body: %{"status" => status}}} end)

        assert Client.create_bound_token_review("node-token", "kura-volume-keys.tuist.dev", opts) ==
                 {:error, :unauthenticated}
      end
    end
  end

  describe "Amp provider workload identity" do
    @tag :tmp_dir
    test "requires explicit confirmation of the dedicated audience", %{tmp_dir: tmp_dir} do
      opts = in_cluster_opts(tmp_dir)

      for audiences <- [nil, ["tuist-sandboxes"], ["tuist-amp-orbs"]] do
        expect(Req, :request, fn request ->
          assert JSON.decode!(request[:body])["spec"]["audiences"] == ["tuist-amp-orbs"]

          status = %{
            "authenticated" => true,
            "user" => %{"username" => "system:serviceaccount:amp:provider", "uid" => "sa-uid"}
          }

          status = if audiences, do: Map.put(status, "audiences", audiences), else: status
          {:ok, %Req.Response{status: 200, body: %{"status" => status}}}
        end)

        if audiences == ["tuist-amp-orbs"] do
          assert {:ok, %{name: "provider", namespace: "amp"}} = Client.create_amp_provider_token_review("projected", opts)
        else
          assert {:error, :unauthenticated} = Client.create_amp_provider_token_review("projected", opts)
        end
      end
    end
  end

  describe "get_persistent_volume/2" do
    @tag :tmp_dir
    test "reads the cluster-scoped volume", %{tmp_dir: tmp_dir} do
      opts = in_cluster_opts(tmp_dir)

      expect(Req, :request, fn request_opts ->
        assert request_opts[:method] == :get
        assert request_opts[:url] == "https://kubernetes.default.svc:443/api/v1/persistentvolumes/pvc-a"
        {:ok, %Req.Response{status: 200, body: %{"metadata" => %{"name" => "pvc-a"}}}}
      end)

      assert Client.get_persistent_volume("pvc-a", opts) == {:ok, %{"metadata" => %{"name" => "pvc-a"}}}
    end
  end

  defp in_cluster_opts(tmp_dir) do
    token_path = Path.join(tmp_dir, "token")
    ca_path = Path.join(tmp_dir, "ca.crt")
    File.write!(token_path, "in-cluster-token\n")
    File.write!(ca_path, "test-ca")
    [env: Env, token_path: token_path, ca_path: ca_path]
  end

  defp kubeconfig(%{token: token}) do
    kubeconfig_user("token: #{token}")
  end

  defp kubeconfig(%{client_certificate: cert, client_key: key}) do
    kubeconfig_user("""
    client-certificate-data: #{Base.encode64(cert)}
    client-key-data: #{Base.encode64(key)}
    """)
  end

  defp kubeconfig_user(user) do
    """
    apiVersion: v1
    current-context: us-east
    clusters:
      - name: us-east
        cluster:
          server: https://kubernetes.us-east.example.com
          certificate-authority-data: #{Base.encode64("test-ca")}
    contexts:
      - name: us-east
        context:
          cluster: us-east
          user: tuist
    users:
      - name: tuist
        user:
    #{indent(user, 8)}
    """
  end

  defp indent(contents, spaces) do
    padding = String.duplicate(" ", spaces)

    contents
    |> String.trim_trailing()
    |> String.split("\n")
    |> Enum.map_join("\n", &(padding <> &1))
  end
end
