defmodule TuistCommon.MixProject do
  use Mix.Project

  def project do
    [
      app: :tuist_common,
      version: "0.1.0",
      elixir: "~> 1.16",
      elixirc_paths: elixirc_paths(Mix.env()),
      elixirc_options: [check_cwd: false],
      start_permanent: Mix.env() == :prod,
      deps: deps()
    ]
  end

  def application do
    [
      extra_applications: [:logger]
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support", "credo"]
  defp elixirc_paths(:dev), do: ["lib", "credo"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:sentry, "~> 11.0.4"},
      {:bandit, "~> 1.0"},
      {:castore, "~> 1.0.22"},
      {:ch,
       git: "https://github.com/tuist/ch.git",
       branch: "codex/experimental-transactions",
       override: true},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      # The ch fork asks for db_connection ~> 2.9.0. 2.10.3 fixes
      # EEF-CVE-2026-133555 and runs with it, as it does in server.
      {:db_connection, "~> 2.10.3", override: true},
      {:ecto, "~> 3.13"},
      # The ch and ecto_ch forks keep ecto at 3.13, which asks for decimal 2.
      # decimal 3 fixes EEF-CVE-2026-32686 and runs with them, as it does in server.
      {:decimal, "~> 3.1", override: true},
      {:ecto_ch,
       git: "https://github.com/tuist/ecto_ch.git", branch: "codex/experimental-transactions"},
      {:ex_aws, "~> 2.8"},
      {:finch, "~> 0.21.0"},
      {:phoenix, "~> 1.7"},
      {:prom_ex, git: "https://github.com/pepicrft/prom_ex", branch: "finch"},
      {:opentelemetry_api, "~> 1.4"},
      {:plug, "~> 1.14"},
      {:req, "~> 0.5"},
      {:mimic, "~> 1.7", only: :test}
    ]
  end
end
