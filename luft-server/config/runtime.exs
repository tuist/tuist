import Config

config :luft_server, dns_cluster_query: System.get_env("DNS_CLUSTER_QUERY")
config :luft_server, git_endpoint: System.get_env("LUFT_GIT_ENDPOINT")

# Dedicated keys for stored credentials and data, newest first, comma-separated
# (`LuftServer.CredentialEncryption`). Production requires one (below);
# elsewhere, unset, both use SECRET_KEY_BASE.
credential_encryption_keys =
  "CREDENTIAL_ENCRYPTION_KEYS"
  |> System.get_env("")
  |> String.split(",", trim: true)
  |> Enum.map(&String.trim/1)

if Enum.any?(credential_encryption_keys, &(byte_size(&1) < 32)) do
  raise "every CREDENTIAL_ENCRYPTION_KEYS key must be at least 32 bytes (mix phx.gen.secret)."
end

config :luft_server, credential_encryption_keys: credential_encryption_keys

if System.get_env("PHX_SERVER") do
  config :luft_server, LuftServerWeb.Endpoint, server: true
end

if config_env() == :prod do
  fetch! = fn name ->
    System.get_env(name) || raise "environment variable #{name} is missing."
  end

  # Production never keys stored credentials or data off SECRET_KEY_BASE
  # alone, and reads values still under it only while
  # CREDENTIAL_ENCRYPTION_LEGACY_FALLBACK (credentials) or
  # DATA_ENCRYPTION_LEGACY_FALLBACK (data) is on, until
  # `LuftServer.CredentialEncryption.reencrypt_stored/0` has moved them to a
  # dedicated key.
  if credential_encryption_keys == [] do
    raise "CREDENTIAL_ENCRYPTION_KEYS is required: stored credentials must not depend on SECRET_KEY_BASE."
  end

  config :luft_server,
    credential_encryption_legacy_fallback:
      System.get_env("CREDENTIAL_ENCRYPTION_LEGACY_FALLBACK") in ["1", "true"],
    data_encryption_legacy_fallback:
      System.get_env("DATA_ENCRYPTION_LEGACY_FALLBACK") in ["1", "true"]

  public_url = System.get_env("PUBLIC_URL", "https://luft.work")
  secret_key_base = fetch!.("SECRET_KEY_BASE")
  %URI{host: host} = URI.parse(public_url)

  # TLS to the CNPG cluster, verified against its CA, when the chart mounts it
  # (`postgresql.clientTLS`). Postgrex then checks the certificate against the
  # URL's host, `<cluster>-rw.<namespace>`, which CNPG's certificate lists.
  database_ssl =
    case System.get_env("DATABASE_SSL_CA_CERT_FILE") do
      path when path in [nil, ""] -> false
      path -> [cacertfile: path]
    end

  config :luft_server, LuftServer.Repo,
    url: fetch!.("DATABASE_URL"),
    ssl: database_ssl,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10")

  config :luft_server, LuftServerWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      ip: {0, 0, 0, 0, 0, 0, 0, 0},
      port: String.to_integer(System.get_env("PORT") || "8080")
    ],
    secret_key_base: secret_key_base

  config :luft_server,
    # `LuftServer.Secrets`: the same value, read by the domain without the endpoint.
    secret_key_base: secret_key_base,
    tuist_issuer: System.get_env("TUIST_URL", "https://tuist.dev"),
    public_url: public_url,
    oauth_client_id: fetch!.("LUFT_SERVER_OAUTH_CLIENT_ID"),
    oauth_client_secret: fetch!.("LUFT_SERVER_OAUTH_CLIENT_SECRET"),
    # Optional: without it, ChatGPT subscriptions can't be connected.
    chatgpt_client_id: System.get_env("LUFT_CHATGPT_CLIENT_ID")
end
