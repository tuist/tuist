defmodule Tuist.MixProject do
  use Mix.Project

  # Threads uses Tuist's remote sandboxes, never Condukt's native backends.
  System.put_env("CONDUKT_BASHKIT_DISABLE", "1")
  System.put_env("CONDUKT_MICROSANDBOX_DISABLE", "1")

  def project do
    [
      app: :tuist,
      version: "0.1.0",
      elixir: "~> 1.19",
      elixirc_paths: elixirc_paths(Mix.env()),
      elixirc_options: [check_cwd: false],
      test_paths: ["test"],
      start_permanent: Enum.member?([:prod, :stag, :can], Mix.env()),
      releases: releases(),
      aliases: aliases(),
      tuist: [
        project: "tuist/server",
        # The lumis and mdex_native NIFs exceed the 64 MiB snapshot limit. Their
        # builders still let the dependents (mdex) be cached.
        cache: [portable: true, builders: cache_builders(), exclude: [:lumis, :mdex_native]],
        # CI runs skip the tests their changes can't reach. The project's run
        # policy on the server decides when a run on main runs every test and
        # records the per-test evidence selection reads (see
        # docs/coverage-test-selection.md).
        selective_testing: [strategy: :coverage],
        # Coverage and selection only look at the server and its in-repository
        # path dependencies (added for us), so changes to the repository's
        # other projects neither appear in coverage nor make selection fall
        # back. The root mise.toml pins the Erlang and Elixir the tests run on;
        # laws/ is a separate Lean project the tests never load.
        coverage: [paths: ["**", "../mise.toml", "!laws/**"]]
      ],
      deps: deps(),
      compilers: compilers(Mix.env()),
      phoenix_live_view: [colocated_assets: [node_modules_path: "node_modules"]],
      listeners: [Phoenix.CodeReloader]
    ]
  end

  # Configuration for the OTP application.
  #
  # Type `mix help compile.app` for more information.
  def application do
    [
      mod: {Tuist.Application, []},
      included_applications: [:fun_with_flags, :fun_with_flags_ui],
      extra_applications: [:logger, :runtime_tools, :os_mon, :ssh, :inets]
    ]
  end

  # Specifies which paths to compile per environment.
  defp elixirc_paths(:test), do: ["lib", "test/support", "credo"]
  defp elixirc_paths(:dev), do: ["lib", "credo"]
  defp elixirc_paths(_), do: ["lib"]

  # Boundary verifies a large module graph and makes content edits slow in dev.
  defp compilers(:dev), do: [:phoenix_live_view] ++ Mix.compilers()
  defp compilers(_env), do: [:phoenix_live_view, :boundary] ++ Mix.compilers()

  # Specifies your project dependencies.
  #
  # Type `mix help deps` for examples and options.
  defp deps do
    [
      {:phoenix, "~> 1.7"},
      {:phoenix_ecto, "~> 4.4"},
      {:ecto_sql, "~> 3.12"},
      {:db_connection, "~> 2.10.3", override: true},
      {:postgrex, ">= 0.0.0"},
      {:phoenix_html, "~> 4.0"},
      {:phoenix_live_reload, "~> 1.6.1", only: :dev},
      {:phoenix_live_view, "~> 1.2.0"},
      {:phoenix_view, "~> 2.0"},
      {:floki, ">= 0.33.0"},
      {:html2markdown, "~> 0.3.1"},
      {:phoenix_live_dashboard, "~> 0.8.4"},
      {:heroicons,
       github: "tailwindlabs/heroicons", tag: "v2.1.1", sparse: "optimized", app: false, compile: false, depth: 1},
      {:bamboo, "~> 2.4"},
      {:bamboo_ses, "~> 0.5.0"},
      {:finch, "~> 0.24.0", override: true},
      {:telemetry_metrics, "~> 1.0"},
      {:telemetry_poller, "~> 1.0"},
      {:gettext, "~> 1.0", override: true},
      {:jason, "~> 1.2"},
      {:toml, "~> 0.7"},
      {:libcluster, "~> 3.5"},
      {:bandit, "~> 1.15", override: true},
      # Keep the production WebSocket adapter while qualifying storage changes;
      # upgrading this otherwise re-resolved transitive dependency is separate.
      {:websock_adapter, "0.6.0", override: true},
      # The WebSocket upgrade crash that originally held this at 1.19.2
      # (ArgumentError ":upgrade not a binary") came from the header validation
      # 1.19.3 added to `Plug.Conn.inform/3`, which rejected atom header keys.
      # 1.19.4 fixed it by normalising the key, so later releases upgrade cleanly. The
      # pin stays because plug is otherwise an unconstrained transitive dep and
      # every `mix deps.get` re-resolves it to the latest, churning the lock and
      # forcing full recompiles. 1.20.5 caps JSON decoding at about 2MB of dense
      # JSON by default, so the endpoint's parser sets `:max_parse_heap_size`
      # for the 50MB bodies it accepts.
      {:plug, "1.20.5", override: true},
      {:credo, "== 1.7.19", only: [:dev, :test], runtime: false},
      {:sentry, "~> 11.0.4"},
      {:tower, "0.8.0"},
      {:tower_opentelemetry, "~> 0.2.0"},
      {:hackney, "~> 4.12", override: true},
      {:httpoison, "~> 3.0", override: true},
      {:castore, "~> 1.0.22"},
      {:certifi, "~> 2.18", override: true},
      {:uniq, "~> 0.6"},
      {:ex_aws, "~> 2.8"},
      {:ex_aws_s3, "~> 2.6"},
      {:ex_cldr, "~> 2.37"},
      {:ex_cldr_numbers, "~> 2.38"},
      {:decimal, "~> 3.1", override: true},
      {:mimic, "~> 2.0", only: :test},
      {:ymlr, "~> 5.0"},
      {:open_api_spex, "~> 3.22"},
      {:oban, "~> 2.24"},
      {:oban_web, "~> 2.13"},
      {:bcrypt_elixir, "~> 3.0"},
      {:stripity_stripe, "~> 3.1"},
      {:ueberauth, "~> 0.10.8"},
      {:ueberauth_github, "~> 0.8"},
      {:ueberauth_google, "~> 0.12"},
      {:ueberauth_apple, "~> 0.8.0"},
      {:req, "~> 0.6.2"},
      {:hex_core, "~> 0.22.0"},
      {:condukt, path: "../condukt", override: true},
      # Earlier ReqLLM releases use newer Finch APIs without declaring the dependency.
      {:req_llm, "~> 1.29.0", override: true},
      {:telemetry_test, "~> 0.1.2"},
      {:saxy, "~> 1.6"},
      {:sweet_xml, "~> 0.7.4"},
      {:flop, "~> 0.26.7"},
      {:timex, "~> 3.7.13"},
      {:prom_ex, git: "https://github.com/pepicrft/prom_ex", branch: "finch"},
      # PromEx's standalone metrics server still runs on Cowboy even though
      # the Phoenix endpoint runs on Bandit.
      {:plug_cowboy, "~> 2.7"},
      {:ranch, "~> 2.2.0", override: true},
      {:hammer, "~> 7.0"},
      {:guardian, "~> 2.3"},
      {:guardian_db, "~> 3.0"},
      {:uuidv7, "~> 1.0"},
      {:decorator, "~> 1.4"},
      {:jose, "~> 1.11"},
      {:ecto_psql_extras, "~> 0.8.1"},
      # Pinned to the open PR `whitfin/cachex#433` (TBK145/cachex@patch-1),
      # which renames cachex's internal `@type record` so it stops colliding
      # with Elixir 1.19's new builtin `record/0` type. Revert to a hex
      # version once the PR lands upstream.
      {:cachex, github: "TBK145/cachex", ref: "72822750eacef403135ad7413f654d40719fbd9f", override: true},
      {:excellent_migrations, "~> 0.1.8"},
      {:ex_aws_sts, "~> 2.2"},
      {:qr_code, "~> 3.2.0"},
      {:nimble_totp, "~> 1.0"},
      {:wax_, "~> 0.7"},
      {:yaml_elixir, "~> 2.11"},
      {:retry, "~> 0.19"},
      {:redirect, "~> 0.4.0"},
      {:let_me, "~> 1.2"},
      # Pinned to the open upstream fix for intermittent missing tool-call
      # responses. Revert to a Hex version once the fix is released.
      {:emcp, github: "addstar34/emcp", ref: "c687e279cf4f550f69934549a1303312ed3a23b5", override: true},
      {:ex_json_schema, "~> 0.11.5"},
      {:jsv, "~> 0.27"},
      {:ua_parser, "~> 1.8"},
      {:money, "~> 1.15"},
      {:image, "~> 0.60"},
      {:boundary, "~> 0.10", runtime: false},
      {:makeup, "~> 1.2", override: true},
      {:sobelow, "~> 0.14", only: [:dev, :test], runtime: false},
      {:mix_audit, "~> 2.1", only: [:dev, :test], runtime: false},
      {:solid, "~> 1.3"},
      {:plug_minify_html, "~> 0.1.0"},
      {:briefly, "~> 0.5.0"},
      {:fun_with_flags, "~> 1.13.0"},
      {:fun_with_flags_ui, "~> 1.1.0"},
      {:esbuild, "~> 0.10"},
      {:deep_merge, "~> 1.0"},
      {:broadway, "~> 1.2"},
      {:off_broadway_memory, "~> 1.2"},
      {:broadway_dashboard, "~> 0.4.1"},
      {:zxcvbn, "~> 0.3.0"},
      {:styler, "~> 1.8", only: [:dev, :test], runtime: false},
      {:redix, "~> 1.1"},
      {:redis_mutex, "~> 1.1"},
      {:hammer_backend_redis, "~> 7.0"},
      {:ch, git: "https://github.com/tuist/ch.git", branch: "codex/experimental-transactions", override: true},
      {:ecto_ch, git: "https://github.com/tuist/ecto_ch.git", branch: "codex/experimental-transactions", override: true},
      {:noora, path: "../noora"},
      {:zstream, "~> 0.6"},
      {:cloak_ecto, "~> 1.3.0"},
      {:x509, "~> 0.9"},
      # Upstream has no Hex release carrying the commits we depend on, so this
      # tracks git. Pinned to an explicit ref rather than `branch: "master"`:
      # master is 180+ commits ahead and includes a resource-indicator
      # (RFC 8707) rewrite of the token schema and refresh grant, so moving
      # forward has to be a deliberate, reviewed step with the matching
      # migration, not a side effect of `mix deps.update`.
      {:boruta, git: "https://github.com/malach-it/boruta_auth", ref: "f72db0b1a85b3ed1bc4e2b1f5ea77421fa92c7d4"},
      {:minio_server, github: "LostKobrakai/minio_server", only: :dev},
      {:tuist_common, path: "../tuist_common"},
      {:mldsa, path: "../mldsa"},
      {:tuist_ex, path: "../tuist_ex", runtime: false},
      {:slipstream, "~> 1.2.0"},
      {:lazy_html, ">= 0.1.0", only: :test},
      {:peep, "4.2.1", override: true},
      {:langchain, "~> 0.4"},
      {:mdex, "~> 0.13.3"},
      {:mdex_katex, "~> 0.2.1"},
      {:lumis, "~> 0.1.2"},
      {:mdex_mermaid, "~> 0.3"},
      {:html_sanitize_ex, "~> 1.4"},
      {:opentelemetry_api, "~> 1.4"},
      {:opentelemetry, "~> 1.5"},
      {:opentelemetry_exporter, "~> 1.8"},
      # grpcbox is transitive (opentelemetry_exporter) but pinned here: <= 0.17
      # pulls chatterbox 0.15, whose h2_client/h2_connection/h2_frame/h2_settings
      # modules collide with the :h2 app that hackney 4 depends on, and
      # `mix release` refuses to assemble a release with duplicated modules.
      # grpcbox 0.18 requires chatterbox 0.16, which prefixes them chatterbox_h2_*.
      {:grpcbox, "~> 0.18.0", override: true},
      # gRPC listener for events.tuist.dev. Serves the `once.events.v1`
      # protocol on its own port so the interactive HTTP endpoint is
      # untouched; grpc-elixir carries its own cowboy2 HTTP/2 server, so
      # there is no need to teach Bandit gRPC. Since 1.0 the server lives in
      # grpc_server; grpc keeps the client the generated stubs `use`.
      {:grpc_server, "~> 1.1"},
      {:grpc, "~> 1.1"},
      {:protobuf, "~> 0.14"},
      {:protobuf_generate, "~> 0.1", only: [:dev]},
      {:opentelemetry_phoenix, "~> 2.0"},
      {:opentelemetry_ecto,
       github: "open-telemetry/opentelemetry-erlang-contrib", sparse: "instrumentation/opentelemetry_ecto"},
      # The hex package (bancolombia/opentelemetry_finch 0.2.0) is unmaintained since 2022 and
      # crashes its [:finch, :request, :stop] handler on streamed requests (reads response.status
      # off Req's {request, response} accumulator → BadMapError → handler permanently detached).
      # The contrib monorepo version handles streaming results.
      {:opentelemetry_finch,
       github: "open-telemetry/opentelemetry-erlang-contrib", sparse: "instrumentation/opentelemetry_finch"},
      {:opentelemetry_logger_metadata, "~> 0.1"},
      {:opentelemetry_bandit, "~> 0.3"},
      {:opentelemetry_broadway, "~> 0.3"},
      {:loki_logger_handler, "~> 0.2"},
      {:tidewave, "~> 0.5", only: :dev},
      {:carta, "~> 0.2.0"},
      {:browse_chrome, "~> 0.4.0"},
      {:browse, "~> 0.5.0", override: true},
      {:muontrap, "~> 1.7", override: true}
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
      "ecto.create": ["db.create"],
      "ecto.setup": [
        "ecto.create",
        "ecto.migrate",
        "run --no-start priv/repo/timezone.exs",
        "run priv/repo/seeds.exs"
      ],
      "ecto.reset": [
        "ecto.drop",
        "ecto.create",
        "run --no-start priv/repo/timezone.exs",
        "ecto.migrate"
      ],
      compile: &compile/1,
      test: ["ecto.create --quiet", "run --no-start priv/repo/timezone.exs", "ecto.migrate --quiet", "tuist.test"],
      "assets.setup": [
        "cmd --cd ../noora aube install",
        "esbuild.install --if-missing"
      ],
      "assets.build": [
        "cmd --cd ../noora aube run build",
        "esbuild app",
        "esbuild marketing",
        "esbuild docs",
        "esbuild apidocs",
        "esbuild zero_to_bazel",
        "esbuild mcp_apps"
      ],
      "assets.deploy": [
        "esbuild marketing --minify",
        "esbuild docs --minify",
        "esbuild app --minify",
        "esbuild apidocs --minify",
        "esbuild zero_to_bazel --minify",
        "esbuild mcp_apps --minify",
        "phx.digest"
      ]
    ]
  end

  # Mix forwards alias arguments only to the last task in a list. Keep the
  # bootstrap in this project module so --no-compile also skips deps.compile,
  # without requiring an SDK module before a cold worker has loaded it.
  defp compile(args) do
    if "--no-compile" not in args do
      compile_tuist_ex()
    end

    Mix.Task.run("deps.loadpaths", ["--no-compile", "--no-deps-check"])
    Mix.Task.run("tuist.compile", args)
  end

  # `deps.compile` rebuilds every dependency it is given, and a rebuilt fetched
  # dependency makes Mix recompile the whole project. Give it only what
  # `deps.loadpaths` would compile: dependencies that are not ok, and local ones.
  defp compile_tuist_ex do
    deps =
      ["tuist_ex"]
      |> Mix.Dep.filter_by_name(Mix.Dep.load_and_cache(), include_children: true)
      |> Enum.reject(&(Mix.Dep.ok?(&1) and &1.scm.fetchable?()))
      |> Enum.map(&Atom.to_string(&1.app))

    if deps != [], do: Mix.Task.run("deps.compile", deps)
  end

  # Audited compile steps that tuist_ex cannot model on its own. Only
  # bcrypt_elixir and muontrap run a native toolchain. Re-audit when one of these
  # dependencies is updated.
  defp cache_builders do
    precompiled_nif_env = ~w(RUSTLER_PRECOMPILED_FORCE_BUILD_ALL TARGET_ARCH TARGET_VENDOR TARGET_OS TARGET_ABI)

    [
      # The compile alias copies installer/templates/phx_web/components/core_components.ex.eex
      # over priv/templates/phx.gen.live/core_components.ex.eex; the package ships both identical.
      phoenix: [native: false, outputs: []],
      # The compile alias runs `mix format` on published sources that are already formatted.
      peep: [native: false, outputs: []],
      # The compile.app alias creates an empty priv directory.
      minio_server: [native: false, outputs: [], generated: ["priv"]],
      # rebar3 evaluates src/gproc.app.src.script, which only rewrites a "zomp" vsn.
      gproc: [native: false, outputs: []],
      # rebar3 loads the rebar3_ex_doc plugin from `plugins`, which only adds a docs provider.
      otel_http: [native: false, outputs: []],
      # The asn1_compiler dependency generates these from asn1/*.asn1 with OTP's asn1ct.
      wax_: [
        native: false,
        outputs: [],
        generated: for(v <- 1..3, ext <- ~w(erl hrl asn1db), do: "src/AndroidKeyAttestationV#{v}.#{ext}")
      ],
      # RustlerPrecompiled downloads the checksum-pinned NIF for the target triple and NIF
      # version into priv/native; these variables select the target, variant or a source build.
      lumis: [
        native: false,
        outputs: ["priv/native"],
        generated: ["priv/native"],
        env: ~w(LUMIS_BUILD LUMIS_USE_LEGACY_ARTIFACTS) ++ precompiled_nif_env
      ],
      mdex_native: [
        native: false,
        outputs: ["priv/native"],
        generated: ["priv/native"],
        env: ~w(MDEX_NATIVE_BUILD MDEX_NATIVE_USE_LEGACY_ARTIFACTS) ++ precompiled_nif_env
      ]
    ] ++
      case :os.type() do
        # The :file_system compiler builds a C listener on macOS only.
        {:unix, :darwin} -> []
        _ -> [file_system: [native: false, outputs: []]]
      end ++
      if System.get_env("QUIC_BUILD_NIF") == "1" do
        []
      else
        # The rebar3 pre_hooks run c_src/build_nif.sh, which builds the optional NIF
        # only when QUIC_BUILD_NIF=1 and otherwise exits without writing anything.
        [quic: [native: false, outputs: [], env: ["QUIC_BUILD_NIF"]]]
      end ++
      if String.upcase(System.get_env("VIX_COMPILATION_MODE", "PRECOMPILED_NIF_AND_LIBVIPS")) ==
           "PRECOMPILED_NIF_AND_LIBVIPS" do
        # elixir_make extracts the NIF and libvips verified against checksum.exs
        # for the target triple and NIF version; other modes compile C.
        [vix: [native: false, outputs: ["priv/vix.so"], env: ~w(VIX_COMPILATION_MODE TARGET_ARCH TARGET_OS TARGET_ABI)]]
      else
        []
      end ++
      case native_platform() do
        nil ->
          []

        platform ->
          # Plain C builds through elixir_make: cc and make are keyed by their bytes.
          [
            bcrypt_elixir: [platform: platform, outputs: ["priv/bcrypt_nif.so"], tools: ["cc", "make"]],
            muontrap: [platform: platform, outputs: ["priv/muontrap"], tools: ["cc", "make"]]
          ]
      end
  end

  # The Linux distribution release, which fixes the C library and system headers
  # native dependencies compile against, and the architecture. Elsewhere native
  # dependencies are not cached.
  defp native_platform do
    with {:unix, :linux} <- :os.type(),
         {:ok, os_release} <- File.read("/etc/os-release"),
         %{"ID" => id, "VERSION_ID" => version} <-
           ~r/^(ID|VERSION_ID)="?([^"\n]*)"?$/m
           |> Regex.scan(os_release, capture: :all_but_first)
           |> Map.new(&List.to_tuple/1) do
      "#{id}-#{version}-#{:erlang.system_info(:system_architecture)}"
    else
      _ -> nil
    end
  end

  defp releases do
    # FunWithFlags is an included application (Tuist.Application starts its
    # supervisor after PubSub), but fun_with_flags_ui lists it as a regular
    # dependency, which `mix release` rejects. Loading both without starting
    # them keeps the boot order that `included_applications` sets up.
    [tuist: [applications: [fun_with_flags: :load, fun_with_flags_ui: :load]]]
  end
end
