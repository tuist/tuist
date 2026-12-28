defmodule TuistWeb.Internal.SandboxNodeKeysControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  import Ecto.Query

  alias Tuist.Environment
  alias Tuist.Kubernetes.Client
  alias Tuist.Kura.VolumeKeys
  alias Tuist.Kura.VolumeKeys.MLKEM768
  alias Tuist.Repo
  alias Tuist.Sandboxes.NodeKey
  alias Tuist.Sandboxes.NodeKeys

  @username "system:serviceaccount:tuist-sandboxes:tuist-tuist-sandboxd"

  setup do
    root_key = :crypto.strong_rand_bytes(32)
    stub(Environment, :kura_volume_root_keys, fn -> [{"root-a", root_key}] end)
    stub(Environment, :sandboxd_service_account_username, fn -> @username end)

    {static_public, _} = static_key = :crypto.generate_key(:ecdh, :x25519)
    stub(Environment, :kura_volume_transport_keys, fn -> [static_key] end)

    # Unique node names keep async tests from sharing rows.
    node = "sandbox-node-#{System.unique_integer([:positive])}"
    stub_review(node)

    # Records each encapsulation's shared secret so `open/4` can play the client.
    test = self()

    stub(MLKEM768, :encapsulate, fn ek ->
      result = Mimic.call_original(MLKEM768, :encapsulate, [ek])
      with {:ok, shared, ciphertext} <- result, do: send(test, {:mlkem_shared, ciphertext, shared})
      result
    end)

    %{node: node, static_public: static_public, mlkem_public_key: mlkem_public_key()}
  end

  test "issues the node's key sealed to the caller, the same key on every request", %{conn: conn} = context do
    {first, client} = request(conn, context)
    assert first["key_version"] == 1
    key = open(first, client, context)
    assert byte_size(key) == 32

    stored = Repo.get_by!(NodeKey, node_name: context.node)
    assert NodeKeys.unwrap(stored) == {:ok, key}
    refute stored.share["ciphertext"] =~ Base.encode64(key)

    {second, client} = conn |> recycle() |> request(context)
    assert second["ephemeral_public_key"] != first["ephemeral_public_key"]
    assert open(second, client, context) == key
    assert [_] = Repo.all(from(k in NodeKey, where: k.node_name == ^context.node))
  end

  test "gives each node its own key and seals it to that node only", %{conn: conn} = context do
    {response, client} = request(conn, context)
    key = open(response, client, context)

    other = context.node <> "-b"
    stub_review(other)
    {other_response, other_client} = conn |> recycle() |> request(context)
    other_key = open(other_response, other_client, %{context | node: other})

    assert other_key != key
    # A response sealed for one node does not open as another's, nor as a Kura volume key.
    assert open(other_response, other_client, context) == :error
    assert open(response, client, context, "pvc-" <> context.node) == :error
  end

  test "seals with both the ML-KEM-768 and the X25519 secrets", %{conn: conn} = context do
    {client_public, client_private} = :crypto.generate_key(:ecdh, :x25519)
    mlkem_public_key = context.mlkem_public_key
    audience = NodeKeys.audience(client_public, mlkem_public_key)

    stub(Client, :create_bound_token_review, fn
      "node-token", ^audience, _opts ->
        {:ok, %{username: @username, uid: "uid", extra: %{"authentication.kubernetes.io/node-name" => [context.node]}}}

      _token, _audience, _opts ->
        {:error, :unauthenticated}
    end)

    test = self()

    expect(MLKEM768, :encapsulate, fn ek ->
      result = Mimic.call_original(MLKEM768, :encapsulate, [ek])
      send(test, {:mlkem, result})
      result
    end)

    post_key = fn conn, extra ->
      conn
      |> put_req_header("authorization", "Bearer node-token")
      |> post(
        ~p"/_internal/sandboxes/node-key",
        Map.merge(
          %{"public_key" => Base.encode64(client_public), "server_public_key" => Base.encode64(context.static_public)},
          extra
        )
      )
    end

    response = conn |> post_key.(%{"mlkem_public_key" => Base.encode64(mlkem_public_key)}) |> json_response(200)
    mlkem_ciphertext = Base.decode64!(response["mlkem_ciphertext"])
    assert_received {:mlkem, {:ok, mlkem_shared, ^mlkem_ciphertext}}
    ephemeral_public = Base.decode64!(response["ephemeral_public_key"])
    <<ciphertext::binary-size(32), tag::binary-size(16)>> = Base.decode64!(response["ciphertext"])

    sealing_key =
      VolumeKeys.hybrid_sealing_key(%{
        mlkem_shared: mlkem_shared,
        ephemeral_shared: :crypto.compute_key(:ecdh, ephemeral_public, client_private, :x25519),
        static_shared: :crypto.compute_key(:ecdh, context.static_public, client_private, :x25519),
        ephemeral_public: ephemeral_public,
        client_public: client_public,
        server_public: context.static_public,
        mlkem_public_key: mlkem_public_key,
        mlkem_ciphertext: mlkem_ciphertext
      })

    aad = "sandbox-node/" <> context.node <> <<0>> <> Integer.to_string(response["key_version"])
    nonce = Base.decode64!(response["nonce"])
    key = :crypto.crypto_one_time_aead(:aes_256_gcm, sealing_key, nonce, ciphertext, aad, tag, false)
    assert NodeKeys.unwrap(Repo.get_by!(NodeKey, node_name: context.node)) == {:ok, key}

    # The token names the ML-KEM key, so a request stripped of it fails authentication.
    assert conn |> recycle() |> post_key.(%{}) |> json_response(401) == %{"error" => "unauthenticated"}
  end

  test "refuses an authenticated request without an ML-KEM key with 400", %{conn: conn} = context do
    assert {%{"error" => "v2_transport_refused"}, _} =
             request(conn, context, 400, "node-token", %{"mlkem_public_key" => nil})

    refute Repo.get_by(NodeKey, node_name: context.node)

    stub(Client, :create_bound_token_review, fn _token, _audience, _opts -> {:error, :unauthenticated} end)

    assert {%{"error" => "unauthenticated"}, _} =
             conn |> recycle() |> request(context, 401, "node-token", %{"mlkem_public_key" => nil})
  end

  test "rejects a token of another ServiceAccount", %{conn: conn} = context do
    stub(Client, :create_bound_token_review, fn _token, _audience, _opts ->
      {:ok,
       %{
         username: "system:serviceaccount:kura-volumes:kura-volumes-csi-node",
         uid: "uid",
         extra: %{"authentication.kubernetes.io/node-name" => [context.node]}
       }}
    end)

    {response, _client} = request(conn, context, 401)
    assert response == %{"error" => "unauthenticated"}
    assert Repo.all(NodeKey) == []
  end

  test "issues a macOS host's key to its sandbox control Pod's token, in the sandboxes namespace only",
       %{conn: conn} = context do
    stub_macos(context.node)
    {response, client} = request(conn, context)

    assert open(response, client, context) ==
             NodeKey |> Repo.get_by!(node_name: context.node) |> NodeKeys.unwrap() |> elem(1)

    stub_macos(context.node, username: "system:serviceaccount:default:tuist-macos-sandboxd")
    {response, _client} = conn |> recycle() |> request(context, 401)
    assert response == %{"error" => "unauthenticated"}
  end

  test "refuses a macOS token unless it is the live control Pod's on a darwin Node", %{conn: conn} = context do
    # Linux and macOS nodes share one key namespace, so a Pod running as the
    # macOS ServiceAccount on a Linux node must not get that node's LUKS key.
    for {why, opts} <- [
          linux_node: [node_labels: %{"kubernetes.io/os" => "linux"}],
          replaced_node: [node_uid: "node-uid-old"],
          other_pod: [pod_labels: %{"tuist.dev/macos-sandbox-role" => "vm"}],
          replaced_pod: [pod_uid: "pod-uid-old"],
          deleting_pod: [deleting: true],
          unbound_to_pod: [extra: %{}],
          node_not_found: [node: {:error, :not_found}]
        ] do
      stub_macos(context.node, opts)
      {response, _client} = conn |> recycle() |> request(context, 401)
      assert response == %{"error" => "unauthenticated"}, "#{why}: #{inspect(response)}"
    end

    assert Repo.all(from(k in NodeKey, where: k.node_name == ^context.node)) == []
  end

  test "rejects a token not bound to exactly one node", %{conn: conn} = context do
    for extra <- [%{}, %{"authentication.kubernetes.io/node-name" => ["a", "b"]}] do
      stub(Client, :create_bound_token_review, fn _token, _audience, _opts ->
        {:ok, %{username: @username, uid: "uid", extra: extra}}
      end)

      {response, _client} = conn |> recycle() |> request(context, 401)
      assert response == %{"error" => "unauthenticated"}
    end
  end

  test "rejects a token minted for another request key or a missing token", %{conn: conn} = context do
    # The stub only authenticates the audience of the key in the request; a
    # token for one key replayed with another fails.
    {minted_for, _} = :crypto.generate_key(:ecdh, :x25519)
    minted_audience = NodeKeys.audience(minted_for, context.mlkem_public_key)

    stub(Client, :create_bound_token_review, fn
      "node-token", ^minted_audience, _opts ->
        {:ok, %{username: @username, uid: "uid", extra: %{"authentication.kubernetes.io/node-name" => [context.node]}}}

      _token, _audience, _opts ->
        {:error, :unauthenticated}
    end)

    {response, _client} = request(conn, context, 401)
    assert response == %{"error" => "unauthenticated"}

    stub_review(context.node)
    {response, _client} = conn |> recycle() |> request(context, 401, nil)
    assert response == %{"error" => "unauthenticated"}
  end

  test "refuses unknown transport keys and missing configuration", %{conn: conn} = context do
    other = %{context | static_public: elem(:crypto.generate_key(:ecdh, :x25519), 0)}
    {response, _} = request(conn, other, 400)
    assert response == %{"error" => "unknown_server_public_key"}

    stub(Environment, :sandboxd_service_account_username, fn -> nil end)
    reject(&Client.create_bound_token_review/3)
    {response, _} = conn |> recycle() |> request(context, 503)
    assert response == %{"error" => "unavailable"}

    stub(Environment, :sandboxd_service_account_username, fn -> @username end)
    stub(Environment, :kura_volume_root_keys, fn -> [] end)
    {response, _} = conn |> recycle() |> request(context, 503)
    assert response == %{"error" => "unavailable"}
  end

  test "rejects an ML-KEM key that is not an encapsulation key before any TokenReview", %{conn: conn} = context do
    reject(&Client.create_bound_token_review/3)
    {client_public, _} = :crypto.generate_key(:ecdh, :x25519)
    mlkem_public_key = context.mlkem_public_key

    for encoded <- [
          Base.encode64(binary_part(mlkem_public_key, 0, 1183)),
          Base.encode64(<<0xFF, 0xFF>> <> binary_part(mlkem_public_key, 2, 1182)),
          "not base64"
        ] do
      response =
        conn
        |> recycle()
        |> put_req_header("authorization", "Bearer node-token")
        |> post(~p"/_internal/sandboxes/node-key", %{
          "public_key" => Base.encode64(client_public),
          "server_public_key" => Base.encode64(context.static_public),
          "mlkem_public_key" => encoded
        })
        |> json_response(400)

      assert response == %{"error" => "invalid_mlkem_public_key"}
    end
  end

  test "rejects malformed and low-order public keys", %{conn: conn} = context do
    reject(&Client.create_bound_token_review/3)

    for public_key <- ["not base64", Base.encode64(<<1, 2, 3>>), Base.encode64(<<0::256>>)] do
      response =
        conn
        |> recycle()
        |> put_req_header("authorization", "Bearer node-token")
        |> post(~p"/_internal/sandboxes/node-key", %{
          "public_key" => public_key,
          "server_public_key" => Base.encode64(context.static_public)
        })
        |> json_response(400)

      assert response == %{"error" => "invalid_public_key"}
    end
  end

  defp mlkem_public_key do
    "../../../tuist/kura/volume_keys/fixtures/mlkem768.json"
    |> Path.expand(__DIR__)
    |> File.read!()
    |> JSON.decode!()
    |> hd()
    |> Map.fetch!("ek")
    |> Base.decode16!(case: :lower)
  end

  defp stub_macos(node, opts \\ []) do
    username = Keyword.get(opts, :username, "system:serviceaccount:tuist-sandboxes:tuist-macos-sandboxd")

    extra =
      Keyword.get(opts, :extra, %{
        "authentication.kubernetes.io/node-uid" => ["node-uid"],
        "authentication.kubernetes.io/pod-uid" => ["pod-uid"],
        "authentication.kubernetes.io/pod-name" => ["control"]
      })

    stub(Client, :create_bound_token_review, fn _token, _audience, _opts ->
      {:ok, %{username: username, uid: "uid", extra: Map.put(extra, "authentication.kubernetes.io/node-name", [node])}}
    end)

    node_response =
      Keyword.get(
        opts,
        :node,
        {:ok,
         %{
           "metadata" => %{
             "uid" => Keyword.get(opts, :node_uid, "node-uid"),
             "labels" => Keyword.get(opts, :node_labels, %{"kubernetes.io/os" => "darwin"})
           }
         }}
      )

    pod_metadata = %{
      "uid" => Keyword.get(opts, :pod_uid, "pod-uid"),
      "labels" => Keyword.get(opts, :pod_labels, %{"tuist.dev/macos-sandbox-role" => "control"})
    }

    pod_metadata =
      if opts[:deleting], do: Map.put(pod_metadata, "deletionTimestamp", "2026-12-13T00:00:00Z"), else: pod_metadata

    stub(Client, :get_node, fn ^node, _opts -> node_response end)
    stub(Client, :get_pod, fn "tuist-sandboxes", "control" -> {:ok, %{"metadata" => pod_metadata}} end)
  end

  defp stub_review(node) do
    stub(Client, :create_bound_token_review, fn
      "node-token", "sandbox-node-keys.tuist.dev/v1/" <> _ = _audience, _opts ->
        {:ok, %{username: @username, uid: "uid", extra: %{"authentication.kubernetes.io/node-name" => [node]}}}

      _token, _audience, _opts ->
        {:error, :unauthenticated}
    end)
  end

  defp request(conn, context, status \\ 200, token \\ "node-token", extra \\ %{}) do
    {client_public, _} = client = :crypto.generate_key(:ecdh, :x25519)
    conn = if token, do: put_req_header(conn, "authorization", "Bearer #{token}"), else: conn

    response =
      conn
      |> post(
        ~p"/_internal/sandboxes/node-key",
        Map.merge(
          %{
            "public_key" => Base.encode64(client_public),
            "server_public_key" => Base.encode64(context.static_public),
            "mlkem_public_key" => Base.encode64(context.mlkem_public_key)
          },
          extra
        )
      )
      |> json_response(status)

    {response, client}
  end

  # Leaves the message in the mailbox, so a response can be opened repeatedly.
  defp recorded_mlkem_shared(mlkem_ciphertext) do
    receive do
      {:mlkem_shared, ^mlkem_ciphertext, shared} = message ->
        send(self(), message)
        shared
    after
      0 -> flunk("no ML-KEM encapsulation produced this response")
    end
  end

  # The client side of the transport, written out from the documented format,
  # with the ML-KEM shared secret the setup recorded in place of decapsulation.
  defp open(response, {client_public, client_private}, context, aad_context \\ nil) do
    ephemeral_public = Base.decode64!(response["ephemeral_public_key"])
    nonce = Base.decode64!(response["nonce"])
    <<ciphertext::binary-size(32), tag::binary-size(16)>> = Base.decode64!(response["ciphertext"])
    mlkem_ciphertext = Base.decode64!(response["mlkem_ciphertext"])

    key =
      VolumeKeys.hybrid_sealing_key(%{
        mlkem_shared: recorded_mlkem_shared(mlkem_ciphertext),
        ephemeral_shared: :crypto.compute_key(:ecdh, ephemeral_public, client_private, :x25519),
        static_shared: :crypto.compute_key(:ecdh, context.static_public, client_private, :x25519),
        ephemeral_public: ephemeral_public,
        client_public: client_public,
        server_public: context.static_public,
        mlkem_public_key: context.mlkem_public_key,
        mlkem_ciphertext: mlkem_ciphertext
      })

    aad = (aad_context || "sandbox-node/" <> context.node) <> <<0>> <> Integer.to_string(response["key_version"])
    :crypto.crypto_one_time_aead(:aes_256_gcm, key, nonce, ciphertext, aad, tag, false)
  end
end
