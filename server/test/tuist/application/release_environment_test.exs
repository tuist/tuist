defmodule Tuist.Application.ReleaseEnvironmentTest do
  use ExUnit.Case, async: true

  for command <- ~w(start start_iex daemon daemon_iex) do
    test "#{command} requires a private cookie before enabling distribution" do
      {output, status} = environment(unquote(command), [{"RELEASE_COOKIE", nil}])
      assert status == 1
      assert output =~ "requires an explicit private RELEASE_COOKIE"
    end

    test "#{command} fixes the listener and preserves existing Erlang options" do
      {output, 0} = environment(unquote(command))
      assert output =~ "node=formation@127.0.0.1"
      assert output =~ "distribution=name"
      assert output =~ "options=-existing-option -kernel inet_dist_listen_min 9200 inet_dist_listen_max 9200"
    end
  end

  for port <- ["0", "65536", "invalid", "9100 -eval invalid", "999999999999999999999999999"] do
    test "rejects invalid distribution port #{inspect(port)}" do
      {output, status} = environment("start", [{"TUIST_CLUSTER_DISTRIBUTION_PORT", unquote(port)}])
      assert status == 1
      assert output =~ "must be an integer between 1 and 65535"
    end
  end

  for command <- ~w(remote rpc eval stop restart version) do
    test "#{command} does not take the server listener" do
      {output, 0} =
        environment(unquote(command), [
          {"RELEASE_COOKIE", nil},
          {"TUIST_CLUSTER_DISTRIBUTION_PORT", "invalid"}
        ])

      assert output =~ "options=-existing-option"
      refute output =~ "inet_dist_listen"
    end
  end

  test "a standalone server does not need a cluster cookie" do
    {output, 0} = environment("start", [{"TUIST_CLUSTER_DNS_SERVICE", nil}, {"RELEASE_COOKIE", nil}])
    assert output =~ "distribution=none"
    refute output =~ "inet_dist_listen"
  end

  test "explicit distribution cannot fall back to the public image cookie" do
    {output, status} =
      environment("start", [
        {"TUIST_CLUSTER_DNS_SERVICE", nil},
        {"RELEASE_DISTRIBUTION", "name"},
        {"RELEASE_COOKIE", nil}
      ])

    assert status == 1
    assert output =~ "requires an explicit private RELEASE_COOKIE"
  end

  test "an omitted listener uses the documented default" do
    {output, 0} = environment("start", [{"TUIST_CLUSTER_DISTRIBUTION_PORT", nil}])
    assert output =~ "inet_dist_listen_min 9100 inet_dist_listen_max 9100"
  end

  describe "TLS distribution" do
    @describetag :tmp_dir

    # The last -proto_dist entry is the protocol the node dials with.
    for {mode, proto_dist} <- [
          {"accept", "inet_tls inet_tcp"},
          {"on", "inet_tcp inet_tls"},
          {"only", "inet_tls"}
        ] do
      test "#{mode} listens with #{proto_dist} and verifies peers", %{tmp_dir: tmp_dir} do
        {output, 0} = tls_environment(tmp_dir, unquote(mode))

        assert output =~ "-epmd_module tuist_dist_epmd -proto_dist #{unquote(proto_dist)} -ssl_dist_optfile"
        assert output =~ "inet_dist_listen_min 9200"

        optfile = tmp_dir |> Path.join("tuist-ssl-dist.conf") |> File.read!()
        assert optfile =~ "{verify,verify_peer}"
        assert optfile =~ "{fail_if_no_peer_cert,true}"
        assert optfile =~ ~s({server_name_indication,"tuist-server-cluster"})
      end
    end

    test "off keeps TCP distribution", %{tmp_dir: tmp_dir} do
      {output, 0} = tls_environment(tmp_dir, "off")
      refute output =~ "-proto_dist"
    end

    test "fails without the cluster certificate", %{tmp_dir: tmp_dir} do
      without_key = Path.join(tmp_dir, "without-key")
      File.mkdir_p!(without_key)
      for file <- ~w(ca.crt tls.crt), do: File.write!(Path.join(without_key, file), "")

      {output, 1} = tls_environment(tmp_dir, "on", [{"TUIST_CLUSTER_TLS_DIR", without_key}])
      assert output =~ "tls.key"
    end

    test "rejects an unknown mode", %{tmp_dir: tmp_dir} do
      {output, 1} = tls_environment(tmp_dir, "maybe")
      assert output =~ "must be off, accept, on or only"
    end

    test "rejects a TLS port equal to the TCP port", %{tmp_dir: tmp_dir} do
      {output, 1} = tls_environment(tmp_dir, "on", [{"TUIST_CLUSTER_TLS_DISTRIBUTION_PORT", "9200"}])
      assert output =~ "other than the TCP distribution port"
    end

    # Real nodes started with the flags this script produces, dialer on
    # 127.0.0.2 and listener on 127.0.0.3. Neighbouring modes must connect in
    # both directions so a rolling deploy keeps one cluster; the failing pairs
    # are why the chart allows one step per deploy.
    for {{dialer, listener, expected}, index} <-
          Enum.with_index([
            {"off", "off", :tcp},
            {"off", "accept", :tcp},
            {"accept", "off", :tcp},
            {"accept", "on", :tcp},
            {"on", "accept", :tls},
            {"on", "on", :tls},
            {"on", "only", :tls},
            {"only", "on", :tls},
            {"only", "only", :tls},
            {"on", "off", :refused},
            {"accept", "only", :refused}
          ]) do
      test "a #{dialer} node dialing a #{listener} node connects over #{expected}", %{tmp_dir: tmp_dir} do
        write_cluster_certificates(tmp_dir)
        port = 19_100 + unquote(index) * 2

        {_, listener} = start_node(tmp_dir, unquote(listener), "listener", {127, 0, 0, 3}, port)
        {dialer, _} = start_node(tmp_dir, unquote(dialer), "dialer", {127, 0, 0, 2}, port)

        assert dialed_protocol(dialer, listener) == unquote(expected)
      end
    end

    test "a node refuses a peer whose certificate another CA issued", %{tmp_dir: tmp_dir} do
      other = Path.join(tmp_dir, "other")
      File.mkdir_p!(other)
      write_cluster_certificates(tmp_dir)
      write_cluster_certificates(other)

      {_, listener} = start_node(tmp_dir, "on", "listener", {127, 0, 0, 3}, 19_180)
      {dialer, _} = start_node(other, "on", "dialer", {127, 0, 0, 2}, 19_180)

      assert dialed_protocol(dialer, listener) == :refused
    end

    defp write_cluster_certificates(dir) do
      ca_key = X509.PrivateKey.new_ec(:secp256r1)
      ca = X509.Certificate.self_signed(ca_key, "/CN=tuist-server-cluster-ca", template: :root_ca)
      key = X509.PrivateKey.new_ec(:secp256r1)

      cert =
        key
        |> X509.PublicKey.derive()
        |> X509.Certificate.new("/CN=tuist-server-cluster", ca, ca_key,
          extensions: [subject_alt_name: X509.Certificate.Extension.subject_alt_name(["tuist-server-cluster"])]
        )

      File.write!(Path.join(dir, "ca.crt"), X509.Certificate.to_pem(ca))
      File.write!(Path.join(dir, "tls.crt"), X509.Certificate.to_pem(cert))
      File.write!(Path.join(dir, "tls.key"), X509.PrivateKey.to_pem(key))
    end

    defp start_node(dir, mode, name, ip, port) do
      node_dir = Path.join(dir, name)
      File.mkdir_p!(node_dir)

      {output, 0} =
        environment("start", [
          {"TUIST_CLUSTER_DISTRIBUTION_TLS", mode},
          {"TUIST_CLUSTER_TLS_DIR", dir},
          {"TUIST_CLUSTER_DISTRIBUTION_PORT", to_string(port)},
          {"TUIST_CLUSTER_TLS_DISTRIBUTION_PORT", to_string(port + 1)},
          {"TMPDIR", node_dir},
          {"ELIXIR_ERL_OPTIONS", ""}
        ])

      [options] = Regex.run(~r/^options=(.*)$/m, output, capture: :all_but_first)
      address = ip |> Tuple.to_list() |> Enum.join(".")

      {:ok, peer, node} =
        :peer.start(%{
          name: String.to_atom(name),
          host: String.to_charlist(address),
          longnames: true,
          connection: :standard_io,
          args:
            Enum.map(
              ~w(-setcookie release-environment-test -pa #{Path.dirname(:code.which(:tuist_dist_epmd))}
                 -kernel inet_dist_use_interface {#{Enum.join(Tuple.to_list(ip), ",")}} -kernel net_setuptime 3) ++
                String.split(options),
              &String.to_charlist/1
            ),
          env: [{~c"TUIST_CLUSTER_TLS_DISTRIBUTION_PORT", String.to_charlist(to_string(port + 1))}]
        })

      on_exit(fn ->
        try do
          :peer.stop(peer)
        catch
          :exit, _ -> :ok
        end
      end)

      {peer, node}
    end

    defp dialed_protocol(dialer, listener) do
      if :peer.call(dialer, :net_kernel, :connect_node, [listener]) do
        {:ok, {:net_address, _, _, protocol, _}} =
          :peer.call(dialer, :net_kernel, :node_info, [listener, :address])

        protocol
      else
        :refused
      end
    end

    defp tls_environment(tmp_dir, mode, overrides \\ []) do
      for file <- ~w(ca.crt tls.crt tls.key), not File.exists?(Path.join(tmp_dir, file)) do
        File.write!(Path.join(tmp_dir, file), "")
      end

      environment(
        "start",
        [
          {"TUIST_CLUSTER_DISTRIBUTION_TLS", mode},
          {"TUIST_CLUSTER_TLS_DIR", tmp_dir},
          {"TMPDIR", tmp_dir}
        ] ++ overrides
      )
    end
  end

  defp environment(command, overrides \\ []) do
    env = [
      {"RELEASE_COMMAND", command},
      {"RELEASE_DISTRIBUTION", nil},
      {"RELEASE_NODE", nil},
      {"RELEASE_COOKIE", "owned-test-cookie"},
      {"TUIST_CLUSTER_DNS_SERVICE", "formation.local"},
      {"TUIST_CLUSTER_APP_NAME", "formation"},
      {"TUIST_CLUSTER_DISTRIBUTION_PORT", "9200"},
      {"POD_IP", "127.0.0.1"},
      {"ELIXIR_ERL_OPTIONS", "-existing-option"}
    ]

    System.cmd(
      "sh",
      [
        "-c",
        ~s(. "$1"; printf 'node=%s\\ndistribution=%s\\noptions=%s\\n' "$RELEASE_NODE" "$RELEASE_DISTRIBUTION" "$ELIXIR_ERL_OPTIONS"),
        "release-environment-test",
        Path.expand("rel/env.sh.eex")
      ],
      env: Map.to_list(Map.merge(Map.new(env), Map.new(overrides))),
      stderr_to_stdout: true
    )
  end
end
