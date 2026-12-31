defmodule TuistRegistry.MixProject do
  use Mix.Project

  def project do
    [
      app: :tuist_registry,
      version: "0.1.0",
      elixir: "~> 1.18",
      elixirc_paths: elixirc_paths(Mix.env()),
      elixirc_options: [check_cwd: false],
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      deps: deps()
    ]
  end

  def application do
    [
      mod: {TuistRegistry.Application, []},
      extra_applications: [:logger, :runtime_tools]
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:castore, "~> 1.0.22"},
      {:certifi, "~> 2.18", override: true},
      {:sentry, "~> 11.0.4"},
      # Upstream Bandit >= 1.14.1 carries the client-disconnect detection this
      # project forked for (merged upstream as mtrudel/bandit#564 and #566, first
      # released in 1.10.2/1.10.3) and the fixes for the HTTP/1 and HTTP/2
      # advisories open against the fork (EEF-CVE-2026-39803/39805/111101/113436
      # and the rest, fixed by 1.14.1), so the fork is no longer needed.
      {:bandit, "~> 1.14", override: true},
      {:cachex, "~> 3.6"},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:configparser_ex, "~> 5.0"},
      {:ex_aws, "~> 2.8"},
      {:ex_aws_s3, "~> 2.6"},
      {:ex_aws_sts, "~> 2.2"},
      # tuist_common pins 0.21.x. Finch 0.24 closes HTTP/1 connections after timeouts
      # so the next request cannot receive a stale response (Finch #397).
      {:finch, "~> 0.24.0", override: true},
      {:mimic, "~> 1.7", only: :test},
      {:phoenix, "~> 1.7.12"},
      {:phoenix_html, "~> 4.0"},
      {:phoenix_live_view, "~> 1.0"},
      {:phoenix_pubsub, "~> 2.1"},
      {:plug, "~> 1.18"},
      {:plug_cowboy, "~> 2.7"},
      {:prom_ex, git: "https://github.com/pepicrft/prom_ex", branch: "finch"},
      {:req, "~> 0.5"},
      # The ch and ecto_ch forks keep ecto at 3.13, which asks for decimal 2.
      # decimal 3 fixes EEF-CVE-2026-32686 and runs with them, as it does in server.
      {:decimal, "~> 3.1", override: true},
      # The ch fork asks for db_connection ~> 2.9.0. 2.10.3 fixes
      # EEF-CVE-2026-133555 and runs with it, as it does in server.
      {:db_connection, "~> 2.10.3", override: true},
      {:req_fuse, "~> 0.3.2"},
      {:styler, "~> 1.0", only: [:dev, :test], runtime: false},
      {:sweet_xml, "~> 0.7"},
      {:uuid_v7, "~> 0.6"},
      {:ymlr, "~> 5.0"},
      {:tuist_common, path: "../tuist_common"},
      {:opentelemetry_api, "~> 1.4"},
      {:opentelemetry, "~> 1.5"},
      {:opentelemetry_exporter, "~> 1.8"},
      {:opentelemetry_phoenix, "~> 2.0"},
      # The hex package (bancolombia/opentelemetry_finch 0.2.0) is unmaintained and crashes its
      # [:finch, :request, :stop] handler on Req 0.7's streamed {request, acc} results, which
      # permanently detaches it. The contrib version tolerates them (the server uses it too).
      {:opentelemetry_finch,
       github: "open-telemetry/opentelemetry-erlang-contrib", sparse: "instrumentation/opentelemetry_finch"},
      {:opentelemetry_logger_metadata, "~> 0.1"},
      {:opentelemetry_bandit, "~> 0.3"},
      {:loki_logger_handler, "~> 0.2"}
    ]
  end

  defp aliases do
    [
      setup: ["deps.get"]
    ]
  end
end
