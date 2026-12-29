defmodule Tuist.Secrets.Secret do
  @moduledoc """
  A secret in a vault (`Tuist.Secrets.Vault`), whose connections say what can
  receive it.

  `encrypted_value` is encrypted under a key of the secret's own, derived from
  version `key_version` of the account's (`Tuist.AccountKeys`), so it opens for
  no other secret or account.
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias Tuist.Accounts.Account
  alias Tuist.Secrets.Vault

  # The limits of a runner job's variables (`Tuist.Runners.APIJobs`).
  @max_value_bytes 32 * 1024

  # Variables that make a shell, the loader, Git or a language runtime run or
  # load something else before the build's own code. Not a complete list, which
  # is why only someone signed in can add a secret (`Tuist.Secrets`).
  @code_prefixes ~w(LD_ DYLD_ GIT_CONFIG)
  @code_names ~w(
    BASH_ENV BASHOPTS CDPATH ENV HOME IFS PATH PROMPT_COMMAND PS4 SHELL SHELLOPTS ZDOTDIR
    GIT_ASKPASS GIT_EDITOR GIT_EXEC_PATH GIT_EXTERNAL_DIFF GIT_PAGER GIT_PROXY_COMMAND GIT_SSH GIT_SSH_COMMAND GIT_TEMPLATE_DIR SSH_ASKPASS
    CLASSPATH GRADLE_OPTS JAVA_HOME JAVA_OPTS JAVA_TOOL_OPTIONS JDK_JAVA_OPTIONS _JAVA_OPTIONS
    DEVELOPER_DIR NODE_OPTIONS NODE_PATH PERL5DB PERL5LIB PERL5OPT PYTHONHOME PYTHONPATH PYTHONSTARTUP RUBYLIB RUBYOPT
  )

  @primary_key {:id, UUIDv7, autogenerate: true}
  schema "account_secrets" do
    field :name, :string
    field :value, :binary, virtual: true, redact: true
    field :encrypted_value, :binary, redact: true
    field :key_version, :integer
    # When a job last received it, from the log.
    field :last_used_at, :utc_datetime_usec, virtual: true

    belongs_to :account, Account
    belongs_to :vault, Vault, type: UUIDv7

    timestamps(type: :utc_datetime)
  end

  def changeset(secret, attrs) do
    secret
    |> cast(attrs, [:account_id, :vault_id, :name, :value])
    |> validate_required([:account_id, :vault_id, :name, :value])
    |> validate_format(:name, ~r/\A[A-Za-z_][A-Za-z0-9_]*\z/,
      message: "must start with a letter or underscore and contain only letters, digits and underscores"
    )
    |> validate_length(:name, max: 255)
    |> validate_change(:name, fn :name, name ->
      cond do
        String.starts_with?(String.upcase(name), "TUIST_") -> [name: "can't start with TUIST_, which Tuist sets itself"]
        changes_code?(name) -> [name: "is reserved, because it can change what a build runs"]
        true -> []
      end
    end)
    |> validate_change(:value, fn :value, value ->
      if byte_size(value) > @max_value_bytes, do: [value: "must be at most 32 KB"], else: []
    end)
    |> unique_constraint(:name, name: :account_secrets_vault_id_name_index, message: "is already taken")
  end

  @doc "Whether a variable with this name can change what a build runs, so no secret may have it."
  def changes_code?(name) do
    upcased = String.upcase(name)
    upcased in @code_names or String.starts_with?(upcased, @code_prefixes)
  end
end
