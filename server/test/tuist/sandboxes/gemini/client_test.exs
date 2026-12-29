defmodule Tuist.Sandboxes.Gemini.ClientTest do
  use ExUnit.Case, async: true
  use Mimic

  alias Tuist.Environment
  alias Tuist.Sandboxes.Gemini.Client

  setup do
    stub(Environment, :gemini_api_url, fn -> "https://gemini.test" end)
    :ok
  end

  defp assert_authenticated(%Req.Request{} = request, env_id \\ "env-123") do
    assert request.options.base_url == "https://gemini.test"
    assert Req.Request.get_header(request, "x-goog-environment-key") == ["ek_live_secret"]
    assert Req.Request.get_header(request, "x-goog-environment-id") == [env_id]
  end

  describe "create_environment/1" do
    test "creates a self_hosted environment and strips an environments/ prefix" do
      expect(Req, :post, fn request, opts ->
        assert request.options.base_url == "https://gemini.test"
        assert Req.Request.get_header(request, "x-goog-api-key") == ["AIza_one_time_key"]
        assert opts[:url] == "/v1beta/environments"
        assert opts[:json] == %{"mode" => "self_hosted"}

        {:ok,
         %Req.Response{
           status: 200,
           body: %{"id" => "environments/2d08f6d4-gem", "environment_key" => "ek_gemini_created"}
         }}
      end)

      assert {:ok, %{environment_id: "2d08f6d4-gem", environment_key: "ek_gemini_created"}} =
               Client.create_environment("AIza_one_time_key")
    end
  end

  describe "lease_interactions/4" do
    test "claims queued interactions and parses ProtoJSON poll_backoff" do
      lease = %{
        "interaction_id" => "int_1",
        "lease_token" => "lt_v1_abc",
        "lease_generation" => "1"
      }

      expect(Req, :post, fn request, opts ->
        assert_authenticated(request)
        assert opts[:url] == "/v1beta/environments:leaseInteractions"

        assert opts[:json] == %{
                 "worker_id" => "tuist-worker",
                 "environment_id" => "env-123",
                 "max_new_interactions" => 1
               }

        {:ok, %Req.Response{status: 200, body: %{"leases" => [lease], "poll_backoff" => "3s"}}}
      end)

      assert {:ok, %{leases: [returned], poll_backoff_ms: 3_000}} =
               Client.lease_interactions("env-123", "ek_live_secret", "tuist-worker")

      assert returned["interaction_id"] == "int_1"
      assert returned["environment_id"] == "env-123"
      assert returned["lease_token"] == "lt_v1_abc"
    end

    test "handles empty leases and object/numeric poll_backoff" do
      expect(Req, :post, fn _request, _opts ->
        {:ok,
         %Req.Response{status: 200, body: %{"leases" => [], "poll_backoff" => %{"seconds" => 2, "nanos" => 500_000_000}}}}
      end)

      assert {:ok, %{leases: [], poll_backoff_ms: 2_500}} =
               Client.lease_interactions("env-123", "ek_live_secret", "tuist-worker")
    end

    test "maps auth, rate-limit, not-found, and redacted HTTP errors" do
      expect(Req, :post, fn _request, _opts ->
        {:ok, %Req.Response{status: 429, body: %{}, headers: %{"retry-after" => ["5"]}}}
      end)

      assert {:error, :rate_limited} = Client.lease_interactions("env-123", "ek_live_secret", "tuist-worker")

      expect(Req, :post, fn _request, _opts -> {:ok, %Req.Response{status: 401, body: %{}}} end)
      assert {:error, :unauthorized} = Client.lease_interactions("env-123", "ek_live_secret", "tuist-worker")

      expect(Req, :post, fn _request, _opts -> {:ok, %Req.Response{status: 404, body: %{}}} end)
      assert {:error, :not_found} = Client.lease_interactions("env-123", "ek_live_secret", "tuist-worker")

      expect(Req, :post, fn _request, _opts ->
        {:ok, %Req.Response{status: 500, body: ~s({"lease_token":"lt_v1_secret","error":"boom"})}}
      end)

      assert {:error, {:http, 500, detail}} = Client.lease_interactions("env-123", "ek_live_secret", "tuist-worker")
      refute detail =~ "lt_v1_secret"
      assert detail =~ "[REDACTED]"

      expect(Req, :post, fn _request, _opts ->
        {:ok,
         %Req.Response{
           status: 500,
           body: %{"lease_token" => "lt_v1_map_secret", "environment_key" => "ek_map_secret", "status" => "INTERNAL"}
         }}
      end)

      assert {:error, {:http, 500, map_detail}} = Client.lease_interactions("env-123", "ek_live_secret", "tuist-worker")
      refute map_detail =~ "lt_v1_map_secret"
      refute map_detail =~ "ek_map_secret"
      assert map_detail =~ "[REDACTED]"
    end
  end

  describe "heartbeat/5" do
    test "renews an active lease with max_new_interactions: 0" do
      expect(Req, :post, fn request, opts ->
        assert_authenticated(request)

        assert opts[:json] == %{
                 "worker_id" => "tuist-worker",
                 "environment_id" => "env-123",
                 "max_new_interactions" => 0,
                 "active_leases" => [%{"interaction_id" => "int_1", "lease_token" => "lt_v1_abc"}]
               }

        {:ok,
         %Req.Response{status: 200, body: %{"leases" => [%{"interaction_id" => "int_1", "lease_token" => "lt_v1_abc"}]}}}
      end)

      assert {:ok, :renewed} = Client.heartbeat("env-123", "ek_live_secret", "tuist-worker", "int_1", "lt_v1_abc")
    end

    test "returns :cancelled when the interaction is no longer in leases or returns 404/409" do
      expect(Req, :post, fn _request, _opts -> {:ok, %Req.Response{status: 200, body: %{"leases" => []}}} end)
      assert {:ok, :cancelled} = Client.heartbeat("env-123", "ek_live_secret", "tuist-worker", "int_1", "lt_v1_abc")

      expect(Req, :post, fn _request, _opts -> {:ok, %Req.Response{status: 409, body: %{}}} end)
      assert {:ok, :cancelled} = Client.heartbeat("env-123", "ek_live_secret", "tuist-worker", "int_1", "lt_v1_abc")
    end
  end

  describe "normalization and redaction" do
    test "strips environments/ prefix from leased environment_id" do
      expect(Req, :post, fn _request, _opts ->
        {:ok,
         %Req.Response{
           status: 200,
           body: %{
             "leases" => [
               %{
                 "interaction_id" => "int_prefixed",
                 "environment_id" => "environments/env-123",
                 "lease_token" => "lt_1"
               }
             ]
           }
         }}
      end)

      assert {:ok, %{leases: [%{"environment_id" => "env-123"}]}} =
               Client.lease_interactions("env-123", "ek_secret", "worker-1")
    end

    test "redacts api_key from create_environment upstream errors" do
      expect(Req, :post, fn _request, _opts ->
        {:ok,
         %Req.Response{
           status: 500,
           body: %{"error" => %{"message" => "upstream failed for AIzaSyRawSecret123"}}
         }}
      end)

      assert {:error, {:http, 500, detail}} = Client.create_environment("AIzaSyRawSecret123")
      refute detail =~ "AIzaSyRawSecret123"
      assert detail =~ "[REDACTED]"
    end
  end
end
