defmodule Tuist.Sandboxes.GrokBuild.ClientTest do
  use ExUnit.Case, async: true
  use Mimic

  alias Tuist.Sandboxes.GrokBuild.Client

  # Answers each request by its method and path, and records it.
  defp stub_api(answers) do
    test = self()

    stub(Req, :request, fn options ->
      %URI{path: path, query: query} = URI.parse(options[:url])
      send(test, {:request, options[:method], path, query && URI.decode_query(query), options[:json]})

      case Map.fetch!(answers, {options[:method], path}) do
        answer when is_function(answer, 1) -> answer.(query && URI.decode_query(query))
        answer -> answer
      end
    end)
  end

  defp response(status, body \\ %{}), do: {:ok, %Req.Response{status: status, body: body}}

  test "reads every page of a pool's queue" do
    stub_api(%{
      {:get, "/v0/private-workers/pending-requests"} => fn
        %{"pageToken" => "p2"} -> response(200, %{"requests" => [%{"id" => "b"}, %{"id" => "a"}]})
        _ -> response(200, %{"requests" => [%{"id" => "a"}], "nextPageToken" => "p2"})
      end
    })

    assert {:ok, [%{"id" => "a"}, %{"id" => "b"}]} = Client.pending_requests("key", "tuist-linux")
    assert_received {:request, :get, _, %{"pool" => "tuist-linux"}, nil}
  end

  test "failing a claim with no turn waiting releases it instead" do
    stub_api(%{
      {:post, "/v0/private-workers/claims/bc%2F1/fail"} => response(400),
      {:post, "/v0/private-workers/claims/bc%2F1/release"} => response(200)
    })

    assert :ok = Client.fail("key", "bc/1", String.duplicate("x", 600))
    assert_received {:request, :post, "/v0/private-workers/claims/bc%2F1/fail", _, %{message: message}}
    assert String.length(message) == 500
    assert_received {:request, :post, "/v0/private-workers/claims/bc%2F1/release", _, _}
  end

  test "releasing a claim that already ended succeeds, and other errors surface" do
    stub_api(%{{:post, "/v0/private-workers/claims/gone/release"} => response(404)})
    assert :ok = Client.release("key", "gone")

    stub_api(%{{:post, "/v0/private-workers/claims/busy/release"} => response(503)})
    assert {:error, {:http, 503}} = Client.release("key", "busy")
  end

  test "a claim another worker holds is a conflict" do
    stub_api(%{{:post, "/v0/private-workers/claim"} => response(409)})
    assert {:error, :conflict} = Client.claim("key", "a1", "tuist-1-aa")
  end
end
