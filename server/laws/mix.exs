defmodule Tuist.Laws.MixProject do
  use Mix.Project

  def project do
    [
      app: :tuist_laws,
      version: "0.1.0",
      elixir: "~> 1.19",
      elixirc_paths: [],
      aliases: [compile: [&compile_sources/1, "compile"]],
      deps: [{:lynx, "== 0.4.0"}]
    ]
  end

  # Compile the production source, not a model or a copy. This project needs
  # neither the Phoenix application nor its databases to verify these laws.
  defp compile_sources(_args) do
    server_build = Path.expand("../_build/#{Mix.env()}/lib", __DIR__)

    unless File.exists?(Path.join(server_build, "tuist/ebin/Elixir.Tuist.Accounts.Account.beam")) do
      Mix.raise("Compile the server first: run MIX_ENV=#{Mix.env()} mix compile from server/")
    end

    server_build |> Path.join("*/ebin") |> Path.wildcard() |> Enum.each(&Code.prepend_path/1)
    File.mkdir_p!(Mix.Project.compile_path())
    Code.prepend_path(Mix.Project.compile_path())
    previous = Code.compiler_options(ignore_module_conflict: true)

    try do
      {:ok, _modules, %{compile_warnings: [], runtime_warnings: []}} =
        Kernel.ParallelCompiler.compile_to_path(
          Enum.map(
            [
              "../atlas/lib/atlas/engineering/errors/drop_buckets.ex",
              "../atlas/lib/atlas/engineering/errors/flush_timer.ex",
              "../condukt/lib/condukt/sandbox/lease.ex",
              "../condukt/lib/condukt/sandbox/lazy.ex",
              "../tuist_common/lib/tuist_common/ingestion/buffer.ex",
              "lib/tuist/shards/bin_packer.ex",
              "lib/tuist/billing/usage_pricing.ex",
              "lib/tuist/runners/prepaid.ex",
              "lib/tuist/runners/concurrency.ex",
              "lib/tuist/key_value_store/load_limiter.ex",
              "lib/tuist_web/large_body_limiter.ex"
            ],
            &Path.expand("../#{&1}", __DIR__)
          ),
          Mix.Project.compile_path(),
          return_diagnostics: true
        )
    after
      Code.compiler_options(previous)
    end
  end
end
