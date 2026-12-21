defmodule Atlas.MixProject do
  use Mix.Project

  def project do
    [
      app: :atlas,
      version: System.get_env("ATLAS_VERSION", "0.1.0"),
      elixir: "~> 1.15",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      deps: deps(),
      compilers: [:phoenix_live_view] ++ Mix.compilers(),
      listeners: [Phoenix.CodeReloader]
    ]
  end

  # Configuration for the OTP application.
  #
  # Type `mix help compile.app` for more information.
  def application do
    [
      mod: {Atlas.Application, []},
      extra_applications: [:logger, :runtime_tools]
    ]
  end

  def cli do
    [
      preferred_envs: [precommit: :test]
    ]
  end

  # Specifies which paths to compile per environment.
  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  # Specifies your project dependencies.
  #
  # Type `mix help deps` for examples and options.
  defp deps do
    [
      {:castore, "~> 1.0.22"},
      {:certifi, "~> 2.18", override: true},
      {:phoenix, "~> 1.8.4"},
      {:phoenix_ecto, "~> 4.5"},
      {:ecto_sql, "~> 3.13"},
      # The ch and ecto_ch forks keep ecto at 3.13, which asks for decimal 2.
      # decimal 3 fixes EEF-CVE-2026-32686 and runs with them, as it does in server.
      {:decimal, "~> 3.1", override: true},
      {:postgrex, ">= 0.0.0"},
      {:ecto_ch, github: "tuist/ecto_ch", ref: "4554ec285a5925ec26128d690c0241cc644fd4fc", override: true},
      {:phoenix_html, "~> 4.1"},
      {:phoenix_live_reload, "~> 1.2", only: :dev},
      {:phoenix_live_view, "~> 1.1.0"},
      {:lazy_html, ">= 0.1.0"},
      {:phoenix_live_dashboard, "~> 0.8.3"},
      {:esbuild, "~> 0.10", runtime: Mix.env() == :dev},
      {:swoosh, "~> 1.16"},
      {:gen_smtp, "~> 1.3"},
      {:mdex, "~> 0.13.0"},
      {:lumis, "~> 0.1"},
      {:req, "~> 0.6"},
      {:mint, "~> 1.0"},
      {:server_sent_events, "~> 1.0"},
      {:ex_aws_auth, "~> 1.3"},
      {:sweet_xml, "~> 0.7"},
      {:toml, "~> 0.7"},
      {:telemetry_metrics, "~> 1.0"},
      {:telemetry_poller, "~> 1.0"},
      {:opentelemetry_api, "~> 1.5"},
      {:opentelemetry, "~> 1.7"},
      {:opentelemetry_exporter, "~> 1.10"},
      {:grpcbox, "~> 0.18"},
      {:gettext, "~> 1.0", override: true},
      {:jason, "~> 1.2"},
      {:dns_cluster, "~> 0.2.0"},
      {:bandit, "~> 1.5"},
      {:noora, path: "../noora"},
      {:money, "~> 1.14"},
      {:forex, "~> 1.1"},
      {:flow, "~> 1.2"},
      {:flop, "~> 0.26.7"},
      {:ueberauth, "~> 0.10"},
      {:ueberauth_google, "~> 0.12"},
      {:uniq, "~> 0.6"},
      {:let_me, "~> 3.0"},
      {:cloak, "~> 1.1"},
      {:cloak_ecto, "~> 1.3"},
      {:muontrap, "~> 1.7"},
      {:briefly, "~> 0.5"},
      {:xlsx_reader, "~> 0.8"},
      {:mimic, "~> 2.0", only: :test},
      {:tidewave, "~> 0.9", only: :dev},
      {:condukt, path: "../condukt", override: true},
      {:mldsa, path: "../mldsa"},
      {:mail, "~> 0.5"},
      {:multipart, "~> 0.4"},
      {:oban, "~> 2.19"},
      {:oban_web, "~> 2.11"},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:quokka, "~> 2.12", only: [:dev, :test], runtime: false},
      {:sentry, "~> 13.0"},
      {:guardian, "~> 2.3"},
      {:guardian_db, "~> 3.0"},
      {:jose, "~> 1.11"},
      # Pinned to the upstream fix for intermittent missing Model Context Protocol tool-call responses.
      # Revert to a Hex version once the fix is released.
      {:emcp, github: "addstar34/emcp", ref: "c687e279cf4f550f69934549a1303312ed3a23b5", override: true},
      {:ex_json_schema, "~> 0.11"},
      # Javex's Hex package declares ExDoc as a dependency. Make it explicit so
      # Mix and Once agree on the graph, but do not start it with the application.
      {:ex_doc, "~> 0.34", runtime: false},
      {:javex, "~> 0.1.5"},
      {:browse, "~> 0.5"},
      {:browse_chrome, "~> 0.4"},
      # Pinned: upstream master's registration allow-list drops the PKCE and
      # public-refresh settings Atlas relies on (see AGENTS.md, Client → Atlas).
      {:boruta, git: "https://github.com/malach-it/boruta_auth", ref: "848755219075105bbcf73c8200d15bd18774f822"}
    ]
  end

  # Aliases are shortcuts or tasks specific to the current project.
  # For example, to install project dependencies and perform other setup tasks, run:
  #
  #     $ mix setup
  #
  # See the documentation for `Mix` for more info on aliases.
  defp aliases do
    [
      setup: ["deps.get", "ecto.setup", "assets.setup", "assets.build"],
      "ecto.setup": ["ecto.create", "ecto.migrate", "run priv/repo/seeds.exs"],
      "ecto.reset": ["ecto.drop", "ecto.setup"],
      test: ["ecto.create --quiet", "ecto.migrate --quiet", "test"],
      "assets.setup": [
        "cmd --cd ../noora aube install",
        "cmd --cd assets npm ci --ignore-scripts",
        "esbuild.install --if-missing"
      ],
      "assets.build": [
        "cmd --cd ../noora aube run build",
        "cmd --cd assets npm run build:labels",
        "compile",
        "esbuild atlas"
      ],
      "assets.deploy": [
        "esbuild atlas --minify",
        "phx.digest"
      ],
      precommit: ["compile --warnings-as-errors", "deps.unlock --unused", "format", "credo", "test"]
    ]
  end
end
