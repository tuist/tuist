defmodule LuftServer.CredentialEncryptionTest do
  use ExUnit.Case, async: true

  alias Ecto.Adapters.SQL.Sandbox
  alias LuftServer.AISubscriptions.Subscription
  alias LuftServer.CredentialEncryption
  alias LuftServer.MCPServers.Server
  alias LuftServer.Repo

  @salt "luft mcp server credential v1"
  @base String.duplicate("b", 64)
  @first String.duplicate("1", 64)
  @second String.duplicate("2", 64)

  test "values written under SECRET_KEY_BASE still read once a dedicated key is added" do
    stored = CredentialEncryption.encrypt(@salt, "token", [@base])

    assert CredentialEncryption.decrypt(@salt, stored, [@first, @base]) == {:ok, "token"}
  end

  test "new values use the newest key, so they no longer depend on SECRET_KEY_BASE" do
    stored = CredentialEncryption.encrypt(@salt, "token", [@first, @base])

    assert CredentialEncryption.decrypt(@salt, stored, [@first]) == {:ok, "token"}
    assert CredentialEncryption.decrypt(@salt, stored, [@base]) == :error
  end

  test "a rotation keeps older values readable until their key is dropped" do
    stored = CredentialEncryption.encrypt(@salt, "token", [@first, @base])

    assert CredentialEncryption.decrypt(@salt, stored, [@second, @first, @base]) ==
             {:ok, "token"}

    assert CredentialEncryption.decrypt(@salt, stored, [@second, @base]) == :error
  end

  test "another credential type's salt does not decrypt the value" do
    stored = CredentialEncryption.encrypt(@salt, "token", [@first])

    assert CredentialEncryption.decrypt("luft ai subscription credential v1", stored, [@first]) ==
             :error
  end

  describe "reencrypt/1" do
    setup do
      owner = Sandbox.start_owner!(Repo, shared: false)
      on_exit(fn -> Sandbox.stop_owner(owner) end)

      %{base: LuftServer.Secrets.key_base()}
    end

    test "moves every stored credential off SECRET_KEY_BASE, and a second run finds nothing left",
         %{base: base} do
      # Written as production writes them today: under SECRET_KEY_BASE.
      Repo.insert!(%Subscription{user_sub: "1", provider: :claude, access_token: "claude-token"})

      Repo.insert!(%Server{
        owner: "user:1",
        name: "MCP",
        url: "https://mcp.example/mcp",
        access_token: "mcp-access",
        refresh_token: "mcp-refresh"
      })

      broken =
        Repo.insert!(%Server{
          owner: "user:2",
          name: "Broken",
          url: "https://broken.example/mcp",
          access_token: "x"
        })

      Repo.query!("UPDATE mcp_servers SET access_token = $1 WHERE id = $2", [
        "sealed under a lost key",
        Ecto.UUID.dump!(broken.id)
      ])

      assert {:ok, %{rewritten: 3, current: 0, undecryptable: 1, changed_meanwhile: 0}} =
               CredentialEncryption.reencrypt(keys: [@first], legacy: base)

      salt = LuftServer.AISubscriptions.EncryptedBinary.salt()
      [[claude]] = Repo.query!("SELECT access_token FROM ai_subscriptions").rows
      assert CredentialEncryption.decrypt(salt, claude, [@first]) == {:ok, "claude-token"}
      assert CredentialEncryption.decrypt(salt, claude, [base]) == :error

      salt = LuftServer.MCPServers.EncryptedBinary.salt()

      [[access, refresh]] =
        Repo.query!("SELECT access_token, refresh_token FROM mcp_servers WHERE owner = 'user:1'").rows

      assert CredentialEncryption.decrypt(salt, access, [@first]) == {:ok, "mcp-access"}
      assert CredentialEncryption.decrypt(salt, refresh, [@first]) == {:ok, "mcp-refresh"}

      # The value no key reads is left as it was.
      assert [["sealed under a lost key"]] =
               Repo.query!("SELECT access_token FROM mcp_servers WHERE owner = 'user:2'").rows

      # Resumable: running again rewrites nothing.
      assert {:ok, %{rewritten: 0, current: 3, undecryptable: 1}} =
               CredentialEncryption.reencrypt(keys: [@first], legacy: base)

      # A rotation moves values under the older dedicated key to the newer one.
      assert {:ok, %{rewritten: 3, current: 0}} =
               CredentialEncryption.reencrypt(keys: [@second, @first], legacy: base)
    end

    test "refuses to run without a dedicated key", %{base: base} do
      assert CredentialEncryption.reencrypt(keys: [], legacy: base) ==
               {:error, :no_dedicated_key}
    end
  end

  # In a child process, so this test process's environment never changes.
  test "production refuses to boot without a dedicated credential key" do
    read = fn keys ->
      System.cmd(
        System.find_executable("elixir"),
        ["-e", ~s|Config.Reader.read!("config/runtime.exs", env: :prod, target: :host)|],
        env: [
          {"CREDENTIAL_ENCRYPTION_KEYS", keys},
          {"DATABASE_URL", nil},
          {"SECRET_KEY_BASE", nil}
        ],
        stderr_to_stdout: true
      )
    end

    {output, status} = read.(nil)
    assert status != 0
    assert output =~ "CREDENTIAL_ENCRYPTION_KEYS is required"

    # With a key, boot gets past the guard (and stops at the next missing variable).
    {output, _status} = read.(@first)
    refute output =~ "CREDENTIAL_ENCRYPTION_KEYS is required"
    assert output =~ ~r/environment variable \w+ is missing/
  end
end
