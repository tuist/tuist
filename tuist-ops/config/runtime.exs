import Config

if System.get_env("PHX_SERVER") do
  config :tuist_ops, TuistOpsWeb.Endpoint, server: true
end

if config_env() == :prod do
  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      Should be a postgres:// URL pointing at the JIT CNPG cluster.
      """

  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      Generate via `mix phx.gen.secret`.
      """

  host = System.get_env("PHX_HOST") || "tuist-ops.tuist.dev"
  port = String.to_integer(System.get_env("PORT") || "4000")

  # TLS to the CNPG cluster, verified against its CA, when the chart mounts it
  # (`postgresql.clientTLS`). Postgrex then checks the certificate against the
  # URL's host, `<cluster>-rw.<namespace>`, which CNPG's certificate lists.
  database_ssl =
    case System.get_env("DATABASE_SSL_CA_CERT_FILE") do
      path when path in [nil, ""] -> false
      path -> [cacertfile: path]
    end

  config :tuist_ops, TuistOps.Repo,
    url: database_url,
    ssl: database_ssl,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    show_sensitive_data_on_connection_error: false

  config :tuist_ops, TuistOpsWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [ip: {0, 0, 0, 0, 0, 0, 0, 0}, port: port],
    secret_key_base: secret_key_base
end
