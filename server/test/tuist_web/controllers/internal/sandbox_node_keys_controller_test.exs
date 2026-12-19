defmodule TuistWeb.Internal.SandboxNodeKeysControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  import Ecto.Query

  alias Tuist.Environment
  alias Tuist.Kubernetes.Client
  alias Tuist.Kura.VolumeKeys
  alias Tuist.Kura.VolumeKeys.HKDF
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

    %{node: node, static_public: static_public}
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

  test "seals with the hybrid transport when the request carries an ML-KEM-768 key", %{conn: conn} = context do
    {client_public, client_private} = :crypto.generate_key(:ecdh, :x25519)
    mlkem_public_key = mlkem_public_key()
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
    assert open(response, {client_public, client_private}, context) == :error

    # The token names the ML-KEM key, so a request stripped of it fails.
    assert conn |> recycle() |> post_key.(%{}) |> json_response(401) == %{"error" => "unauthenticated"}
  end

  test "refuses v2 with 400 once TUIST_KEY_TRANSPORT_REQUIRE_V3 is on, and still issues over v3",
       %{conn: conn} = context do
    stub(Environment, :key_transport_require_v3?, fn -> false end)
    {response, client} = request(conn, context)
    assert byte_size(open(response, client, context)) == 32
    Repo.delete_all(from(k in NodeKey, where: k.node_name == ^context.node))

    stub(Environment, :key_transport_require_v3?, fn -> true end)
    assert {%{"error" => "v2_transport_refused"}, _} = conn |> recycle() |> request(context, 400)
    refute Repo.get_by(NodeKey, node_name: context.node)

    {client_public, _} = :crypto.generate_key(:ecdh, :x25519)

    assert %{"mlkem_ciphertext" => _} =
             conn
             |> recycle()
             |> put_req_header("authorization", "Bearer node-token")
             |> post(~p"/_internal/sandboxes/node-key", %{
               "public_key" => Base.encode64(client_public),
               "server_public_key" => Base.encode64(context.static_public),
               "mlkem_public_key" => Base.encode64(mlkem_public_key())
             })
             |> json_response(200)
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
    review = fn username ->
      stub(Client, :create_bound_token_review, fn _token, _audience, _opts ->
        {:ok, %{username: username, uid: "uid", extra: %{"authentication.kubernetes.io/node-name" => [context.node]}}}
      end)
    end

    review.("system:serviceaccount:tuist-sandboxes:tuist-macos-sandboxd")
    {response, client} = request(conn, context)

    assert open(response, client, context) ==
             NodeKey |> Repo.get_by!(node_name: context.node) |> NodeKeys.unwrap() |> elem(1)

    review.("system:serviceaccount:default:tuist-macos-sandboxd")
    {response, _client} = conn |> recycle() |> request(context, 401)
    assert response == %{"error" => "unauthenticated"}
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
    minted_audience = NodeKeys.audience(minted_for)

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
    mlkem_public_key = mlkem_public_key()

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

  defp stub_review(node) do
    stub(Client, :create_bound_token_review, fn
      "node-token", "sandbox-node-keys.tuist.dev/v1/" <> _ = _audience, _opts ->
        {:ok, %{username: @username, uid: "uid", extra: %{"authentication.kubernetes.io/node-name" => [node]}}}

      _token, _audience, _opts ->
        {:error, :unauthenticated}
    end)
  end

  defp request(conn, context, status \\ 200, token \\ "node-token") do
    {client_public, _} = client = :crypto.generate_key(:ecdh, :x25519)
    conn = if token, do: put_req_header(conn, "authorization", "Bearer #{token}"), else: conn

    response =
      conn
      |> post(~p"/_internal/sandboxes/node-key", %{
        "public_key" => Base.encode64(client_public),
        "server_public_key" => Base.encode64(context.static_public)
      })
      |> json_response(status)

    {response, client}
  end

  # The client side of the transport, written out from the documented format.
  defp open(response, {client_public, client_private}, context, aad_context \\ nil) do
    ephemeral_public = Base.decode64!(response["ephemeral_public_key"])
    nonce = Base.decode64!(response["nonce"])
    <<ciphertext::binary-size(32), tag::binary-size(16)>> = Base.decode64!(response["ciphertext"])

    ikm =
      :crypto.compute_key(:ecdh, ephemeral_public, client_private, :x25519) <>
        :crypto.compute_key(:ecdh, context.static_public, client_private, :x25519)

    key =
      HKDF.derive(ikm, ephemeral_public <> client_public <> context.static_public, "kura-volume-key-transport/v2", 32)

    aad = (aad_context || "sandbox-node/" <> context.node) <> <<0>> <> Integer.to_string(response["key_version"])
    :crypto.crypto_one_time_aead(:aes_256_gcm, key, nonce, ciphertext, aad, tag, false)
  end
end
