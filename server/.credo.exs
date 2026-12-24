alias Credo.Checks.DisallowDirectivesInFunction
alias Credo.Checks.DisallowGlobalStateMutation
alias Credo.Checks.DisallowJason
alias Credo.Checks.DisallowSpec
alias Credo.Checks.DisallowUnsupervisedProcesses
alias Credo.Checks.TimestampsType

%{
  configs: [
    %{
      name: "default",
      files: %{
        included: [
          "lib/",
          "priv/repo/migrations/",
          "test/",
          "verification/"
        ],
        excluded: [~r"/_build/", ~r"/deps/", ~r"/node_modules/"]
      },
      requires: [
        "../tuist_common/credo/checks/**/*.ex"
      ],
      checks: %{
        extra: [
          {Credo.Check.Refactor.Nesting, [max_nesting: 3]},
          # Sentry consumes this reserved key; its request data must not be rendered in console logs.
          {Credo.Check.Warning.MissedMetadataKeyInLoggerConfig,
           metadata_keys: Keyword.fetch!(Application.fetch_env!(:logger, :console), :metadata) ++ [:sentry]},
          {TimestampsType, files: %{included: ["priv/repo/migrations/"]}, allowed_type: :timestamptz},
          {TimestampsType, files: %{included: ["lib/"]}, allowed_type: :utc_datetime},
          {DisallowSpec, []},
          {DisallowDirectivesInFunction, files: %{included: ["lib/", "test/", "verification/"]}},
          {DisallowJason, []},
          {DisallowUnsupervisedProcesses, files: %{included: ["lib/"]}},
          {ExcellentMigrations.CredoCheck.MigrationsSafety, files: %{included: ["priv/repo/migrations/"]}},
          {Credo.Checks.UnusedReturnValue, files: %{excluded: ["priv/repo/migrations/"]}},
          {DisallowGlobalStateMutation, files: %{included: ["test/"]}}
        ],
        disabled: [
          {Credo.Check.Design.TagTODO, []}
        ]
      }
    }
  ]
}
