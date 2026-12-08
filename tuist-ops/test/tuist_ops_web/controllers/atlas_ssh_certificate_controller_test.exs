defmodule TuistOpsWeb.AtlasSSHCertificateControllerTest do
  use TuistOpsWeb.ConnCase, async: true
  use Mimic

  alias TuistOps.Environment
  alias TuistOps.HostSSH.Grant
  alias TuistOps.JIT.TailscaleClient
  alias TuistOps.Repo

  setup :verify_on_exit!

  @email "marek@tuist.dev"
  @thread "T-01a1a59e-55fb-744b-9415-b85a337f24d2"
  @machine "tuist-tuist-rack-fleet-ber1-runner-b03"
  @atlas "system:serviceaccount:atlas-production:atlas"

  setup do
    key = JOSE.JWK.generate_key({:rsa, 2048})
    {_, public} = JOSE.JWK.to_public_map(key)
    jwks = JSON.encode!(%{"keys" => [Map.put(public, "kid", "atlas-key")]})

    stub(Environment, :atlas_token_jwks, fn -> jwks end)
    {ca_public, ca_private} = :crypto.generate_key(:eddsa, :ed25519)
    stub(Environment, :host_ssh_ca_key, fn -> openssh_private_key(ca_public, ca_private) end)

    stub(TailscaleClient, :user_role, fn
      @email -> {:ok, :member}
      "auditor@tuist.dev" -> {:ok, :auditor}
      _ -> {:error, :not_found}
    end)

    {orb_public, _orb_private} = :crypto.generate_key(:eddsa, :ed25519)
    blob = ssh_string("ssh-ed25519") <> ssh_string(orb_public)

    body = %{
      "email" => @email,
      "env" => "production",
      "machine" => @machine,
      "thread_id" => @thread,
      "intent" => "Find what fills the data volume",
      "ttl_seconds" => 1800,
      "public_key" => "ssh-ed25519 " <> Base.encode64(blob) <> " orb",
      "approval_id" => "8c7a4c1e-4a43-4c1b-9d0e-2f1f4d2c9b10"
    }

    %{key: key, body: body, orb_public: orb_public, ca_public: ca_public}
  end

  defp token(key) do
    now = System.system_time(:second)

    claims = %{
      "iss" => "https://kubernetes.default.svc.cluster.local",
      "aud" => ["ops.tuist.dev"],
      "sub" => @atlas,
      "iat" => now,
      "exp" => now + 3600
    }

    key
    |> JOSE.JWT.sign(%{"alg" => "RS256", "kid" => "atlas-key"}, claims)
    |> JOSE.JWS.compact()
    |> elem(1)
  end

  defp post_certificate(conn, key, body) do
    conn
    |> put_req_header("authorization", "Bearer " <> token(key))
    |> put_req_header("content-type", "application/json")
    |> post("/api/v1/atlas/ssh-certificates", JSON.encode!(body))
  end

  defp grant_status(host, email, thread, machine \\ @machine) do
    build_conn()
    |> put_req_header("x-tuist-amp-email", email)
    |> put_req_header("x-tuist-amp-thread-id", thread)
    |> Map.put(:host, host)
    |> get("/api/v1/ssh-grants/#{machine}")
    |> Map.get(:status)
  end

  test "an approved call signs the key for that one host and opens that thread's tunnel", %{
    conn: conn,
    key: key,
    body: body,
    orb_public: orb_public,
    ca_public: ca_public
  } do
    assert grant_status("kube-orb-prod.tuist.dev", @email, @thread) == 403

    response = json_response(post_certificate(conn, key, body), 201)

    assert %{
             "principal" => "diag@" <> @machine,
             "certificate" => line,
             "expires_at" => expires_at
           } = response

    cert = decode_certificate(line)
    assert cert.public_key == orb_public
    assert cert.type == 1
    assert cert.principals == ["diag@" <> @machine]
    assert cert.critical_options == [{"source-address", "100.64.0.0/10,192.168.0.0/16"}]
    assert cert.extensions == ["permit-pty"]
    assert cert.key_id =~ "approver=#{@email}"
    assert cert.key_id =~ "thread=#{@thread}"
    assert cert.key_id =~ "approval=#{body["approval_id"]}"
    assert cert.ca == ca_public
    assert :crypto.verify(:eddsa, :none, cert.signed, cert.signature, [ca_public, :ed25519])

    {:ok, expires_at, _} = DateTime.from_iso8601(expires_at)
    assert DateTime.to_unix(expires_at) == cert.valid_before
    assert (cert.valid_before - System.system_time(:second)) in 1790..1800

    assert grant_status("kube-orb-prod.tuist.dev", @email, @thread) == 200
    # Someone else's orb naming the thread, another thread, another host,
    # another env and the Pomerium door all get nothing.
    assert grant_status("kube-orb-prod.tuist.dev", "pedro@tuist.dev", @thread) == 403

    assert grant_status(
             "kube-orb-prod.tuist.dev",
             @email,
             "T-01a1a59e-55fb-744b-9415-b85a337f24d3"
           ) == 403

    assert grant_status(
             "kube-orb-prod.tuist.dev",
             @email,
             @thread,
             "tuist-tuist-rack-fleet-ber1-runner-b13"
           ) == 403

    assert grant_status("kube-orb-canary.tuist.dev", @email, @thread) == 403
    assert grant_status("kube-prod.tuist.dev", @email, @thread) == 403
  end

  test "staging needs an approved grant too", %{conn: conn, key: key, body: body} do
    assert grant_status("kube-orb-staging.tuist.dev", @email, @thread) == 403
    assert json_response(post_certificate(conn, key, %{body | "env" => "staging"}), 201)
    assert grant_status("kube-orb-staging.tuist.dev", @email, @thread) == 200
  end

  test "the tunnel closes once the grant expires", %{conn: conn, key: key, body: body} do
    assert json_response(post_certificate(conn, key, body), 201)
    Repo.update_all(Grant, set: [expires_at: DateTime.add(DateTime.utc_now(), -1, :second)])
    assert grant_status("kube-orb-prod.tuist.dev", @email, @thread) == 403
  end

  test "an approval issues once", %{conn: conn, key: key, body: body} do
    assert json_response(post_certificate(conn, key, body), 201)
    assert json_response(post_certificate(build_conn(), key, body), 409)
    assert Repo.aggregate(Grant, :count) == 1
  end

  test "an operator grant names the ops principal and nothing else changes", %{
    conn: conn,
    key: key,
    body: body
  } do
    response = json_response(post_certificate(conn, key, Map.put(body, "tier", "operator")), 201)

    assert %{"principal" => "ops@" <> @machine, "tier" => "operator", "certificate" => line} =
             response

    cert = decode_certificate(line)
    assert cert.principals == ["ops@" <> @machine]
    assert cert.key_id =~ "tier=operator"
    assert cert.critical_options == [{"source-address", "100.64.0.0/10,192.168.0.0/16"}]
    assert cert.extensions == ["permit-pty"]
    assert Repo.one!(Grant).tier == "operator"
  end

  test "a call without a tier is a diag grant", %{conn: conn, key: key, body: body} do
    assert %{"principal" => "diag@" <> @machine, "tier" => "diag", "certificate" => line} =
             json_response(post_certificate(conn, key, body), 201)

    assert decode_certificate(line).key_id =~ "tier=diag"
    assert Repo.one!(Grant).tier == "diag"
  end

  test "refuses an unknown tier", %{conn: conn, key: key, body: body} do
    for tier <- ["admin", "", "Operator"] do
      assert json_response(post_certificate(conn, key, Map.put(body, "tier", tier)), 422)
    end

    assert Repo.aggregate(Grant, :count) == 0
  end

  test "signs only Ed25519 keys", %{conn: conn, key: key, body: body} do
    rsa =
      "ssh-rsa " <>
        Base.encode64(ssh_string("ssh-rsa") <> ssh_string(<<1, 0, 1>>) <> ssh_string(<<1>>))

    assert json_response(post_certificate(conn, key, %{body | "public_key" => rsa}), 422)
    assert Repo.aggregate(Grant, :count) == 0
  end

  test "caps the lifetime at an hour", %{conn: conn, key: key, body: body} do
    assert json_response(post_certificate(conn, key, %{body | "ttl_seconds" => 3601}), 422)
    assert Repo.aggregate(Grant, :count) == 0
  end

  test "requires an engineering tailnet role for the approver", %{
    conn: conn,
    key: key,
    body: body
  } do
    assert json_response(
             post_certificate(conn, key, %{body | "email" => "auditor@tuist.dev"}),
             403
           )

    assert Repo.aggregate(Grant, :count) == 0
  end

  test "refuses a machine that is not a Kubernetes object name", %{
    conn: conn,
    key: key,
    body: body
  } do
    assert json_response(
             post_certificate(conn, key, %{body | "machine" => "host,diag@other"}),
             422
           )

    assert Repo.aggregate(Grant, :count) == 0
  end

  test "fails closed without a CA", %{conn: conn, key: key, body: body} do
    stub(Environment, :host_ssh_ca_key, fn -> nil end)
    assert json_response(post_certificate(conn, key, body), 503)
    assert Repo.aggregate(Grant, :count) == 0
  end

  defp ssh_string(data), do: <<byte_size(data)::unsigned-32>> <> data

  # The unencrypted OpenSSH private key format `ssh-keygen -t ed25519 -N ''`
  # writes (OpenSSH's PROTOCOL.key), which is what goes into 1Password.
  defp openssh_private_key(public, private) do
    public_blob = ssh_string("ssh-ed25519") <> ssh_string(public)
    check = :crypto.strong_rand_bytes(4)

    section =
      check <>
        check <> public_blob <> ssh_string(private <> public) <> ssh_string("tuist-host-ssh-ca")

    padding = for i <- 1..rem(8 - rem(byte_size(section), 8), 8)//1, into: <<>>, do: <<i>>

    blob =
      "openssh-key-v1\0" <>
        ssh_string("none") <>
        ssh_string("none") <>
        ssh_string("") <>
        <<1::unsigned-32>> <> ssh_string(public_blob) <> ssh_string(section <> padding)

    lines =
      blob
      |> Base.encode64()
      |> String.graphemes()
      |> Enum.chunk_every(70)
      |> Enum.map_join("\n", &Enum.join/1)

    "-----BEGIN OPENSSH PRIVATE KEY-----\n" <> lines <> "\n-----END OPENSSH PRIVATE KEY-----\n"
  end

  # Reads the certificate back per OpenSSH's PROTOCOL.certkeys.
  defp decode_certificate("ssh-ed25519-cert-v01@openssh.com " <> encoded) do
    blob = Base.decode64!(encoded)
    {"ssh-ed25519-cert-v01@openssh.com", rest} = read(blob)
    {_nonce, rest} = read(rest)
    {public_key, rest} = read(rest)
    <<_serial::unsigned-64, type::unsigned-32, rest::binary>> = rest
    {key_id, rest} = read(rest)
    {principals, rest} = read(rest)
    <<_valid_after::unsigned-64, valid_before::unsigned-64, rest::binary>> = rest
    {critical, rest} = read(rest)
    {extensions, rest} = read(rest)
    {"", rest} = read(rest)
    {ca_blob, rest} = read(rest)
    signed = binary_part(blob, 0, byte_size(blob) - byte_size(rest))
    {signature_blob, ""} = read(rest)
    {"ssh-ed25519", ca_rest} = read(ca_blob)
    {ca, ""} = read(ca_rest)
    {"ssh-ed25519", sig_rest} = read(signature_blob)
    {signature, ""} = read(sig_rest)

    %{
      public_key: public_key,
      type: type,
      key_id: key_id,
      principals: read_all(principals),
      valid_before: valid_before,
      critical_options:
        critical |> read_all() |> pairs() |> Enum.map(fn {k, v} -> {k, elem(read(v), 0)} end),
      extensions: extensions |> read_all() |> pairs() |> Enum.map(fn {k, ""} -> k end),
      ca: ca,
      signed: signed,
      signature: signature
    }
  end

  defp read(<<len::unsigned-32, data::binary-size(len), rest::binary>>), do: {data, rest}

  defp read_all(""), do: []

  defp read_all(data) do
    {item, rest} = read(data)
    [item | read_all(rest)]
  end

  defp pairs([k, v | rest]), do: [{k, v} | pairs(rest)]
  defp pairs([]), do: []
end
