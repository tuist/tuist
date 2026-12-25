defmodule Tuist.Accounts.Account do
  @moduledoc ~S"""
  A module that represents the accounts table.
  """
  use Ecto.Schema

  import Ecto.Changeset
  import Ecto.Query, only: [from: 2]

  alias Tuist.Accounts.AccountCacheEndpoint
  alias Tuist.Accounts.Organization
  alias Tuist.Accounts.User
  alias Tuist.Billing.Subscription
  alias Tuist.Environment
  alias Tuist.Kura.AccountRegionPolicy
  alias Tuist.Projects.Project
  alias Tuist.Runners.ConcurrencyLimit
  alias Tuist.Slack.Installation, as: SlackInstallation
  alias Tuist.Vault.Binary
  alias Tuist.VCS.GitHubAppInstallation

  @derive {
    Flop.Schema,
    filterable: [:customer_id, :current_month_remote_cache_hits_count_updated_at, :search],
    sortable: [:name],
    adapter_opts: [
      custom_fields: [
        search: [
          filter: {__MODULE__, :search_filter, []},
          ecto_type: :string
        ]
      ]
    ]
  }

  # Flop dispatches `:search` custom-field filters here via the MFA declared
  # in `adapter_opts` above; the function is public because Flop calls it
  # with `apply/3`, but it's not meant to be invoked directly. Use Flop
  # filters — `%{field: :search, op: :==, value: "foo"}` — from callers.
  @doc false
  def search_filter(query, %Flop.Filter{value: value}, _opts) when is_binary(value) and value != "" do
    like = "%#{value}%"
    from a in query, where: ilike(a.name, ^like)
  end

  def search_filter(query, _filter, _opts), do: query

  schema "accounts" do
    field :name, :string
    field :kura_tenant_id, :string, read_after_writes: true
    field :billing_email, :string
    field :customer_id, :string
    field :current_month_remote_cache_hits_count_updated_at, :naive_datetime
    field :current_month_cache_egress_megabytes, :integer
    field :current_month_cache_requests, :integer
    field :free_tier_reset_at, :utc_datetime
    # See `Tuist.Accounts.account_credentials_revoked?/2`.
    field :credentials_revoked_at, :utc_datetime
    # Set once a person deleted the organization on their account. See
    # `Tuist.Accounts.organization_deleted?/1`.
    field :organization_deleted_at, :utc_datetime
    field :region, Ecto.Enum, values: [all: 0, europe: 1, usa: 2], default: :all
    field :visibility, Ecto.Enum, values: [private: 0, public: 1], default: :private

    field :cache_write_policy, Ecto.Enum,
      values: [members_and_tokens: 0, tokens_only: 1],
      default: :members_and_tokens

    field :s3_bucket_name, :string
    field :s3_access_key_id, Binary
    field :s3_secret_access_key, Binary
    field :s3_region, :string
    field :s3_endpoint, :string

    field :custom_cache_endpoints_enabled, :boolean, default: false
    field :sandbox_vcpus_limit, :integer, default: 32
    field :sandbox_memory_gb_limit, :integer, default: 64
    field :sandbox_macos_vcpus_limit, :integer, default: 16
    # How many cloud iOS simulators run at once (`Tuist.Sandboxes.Simulators`).
    field :simulator_concurrency_limit, :integer, default: 4
    # How many running sandboxes each member may hold, when the limit is on
    # (`Tuist.Sandboxes.Concurrency`).
    field :sandbox_member_limit_enabled, :boolean, default: false
    field :sandbox_member_running_limit, :integer
    # Whether only a plain sandbox's creator reaches inside it
    # (`Tuist.Sandboxes.creator_access?/2`).
    field :sandbox_creator_only_access, :boolean, default: false
    field :remote_execution_vcpus_limit, :integer, default: 16
    field :remote_execution_memory_gb_limit, :integer, default: 32
    field :runner_trial_started_at, :utc_datetime
    field :runner_trial_ended_at, :utc_datetime
    # When a running trial is scheduled to end; nil keeps it open-ended.
    # `Tuist.Runners.Trials.end_due/1` ends it at this instant.
    field :runner_trial_ends_at, :utc_datetime
    # Set by an operator when a contract includes more cache volume storage
    # than the storage Price's free tier; nil keeps the default. See
    # `Tuist.Runners.CacheVolumeBilling`.
    field :runner_cache_volume_included_gigabytes, :integer

    belongs_to :organization, Organization
    belongs_to :user, User

    has_many(:projects, Project, on_delete: :delete_all)
    has_many(:runner_concurrency_limits, ConcurrencyLimit, on_delete: :delete_all)
    has_many(:subscriptions, Subscription, on_delete: :delete_all)
    has_many(:cache_endpoints, AccountCacheEndpoint, on_delete: :delete_all)
    has_many(:kura_account_region_policies, AccountRegionPolicy, on_delete: :delete_all)
    has_one(:github_app_installation, GitHubAppInstallation, on_delete: :delete_all)
    has_one(:slack_installation, SlackInstallation, on_delete: :delete_all)

    # credo:disable-for-next-line Credo.Checks.TimestampsType
    timestamps(inserted_at: :created_at)
  end

  def update_customer_id_changeset(account, attrs) do
    account
    |> cast(attrs, [
      :customer_id
    ])
    |> validate_required([:customer_id])
  end

  def create_changeset(account, attrs) do
    changeset =
      cast(account, attrs, [
        :name,
        :billing_email,
        :user_id,
        :organization_id,
        :customer_id,
        :current_month_remote_cache_hits_count_updated_at
      ])

    user_id = get_field(changeset, :user_id)

    changeset
    |> validate_required(
      [:name, :billing_email] ++
        if(is_nil(user_id), do: [:organization_id], else: [:user_id])
    )
    |> validate_change(:organization_id, fn :organization_id, organization_id ->
      if not is_nil(user_id) and not is_nil(organization_id) do
        [
          organization_id: "only one of user_id or organization_id can be present",
          user_id: "only one of user_id or organization_id can be present"
        ]
      else
        []
      end
    end)
    |> validate_handle()
    |> unique_constraint([:user_id])
    |> unique_constraint([:organization_id])
  end

  def billing_changeset(account, attrs) do
    cast(account, attrs, [
      :customer_id,
      :current_month_remote_cache_hits_count_updated_at,
      :current_month_cache_egress_megabytes,
      :current_month_cache_requests
    ])
  end

  def runner_trial_changeset(account, attrs) do
    cast(account, attrs, [:runner_trial_started_at, :runner_trial_ended_at, :runner_trial_ends_at])
  end

  def free_tier_reset_changeset(account, attrs) do
    cast(account, attrs, [
      :free_tier_reset_at,
      :current_month_cache_egress_megabytes,
      :current_month_cache_requests
    ])
  end

  def update_changeset(account, attrs) do
    account
    |> cast(attrs, [:name, :region, :billing_email, :cache_write_policy, :custom_cache_endpoints_enabled])
    |> validate_handle()
    |> validate_inclusion(:region, [:all, :europe, :usa])
    |> validate_inclusion(:cache_write_policy, [:members_and_tokens, :tokens_only])
  end

  @doc """
  Toggles whether the account's non-admin dashboards are readable by
  signed-out visitors. Kept out of `update_changeset/2` so the account
  update API can't flip it: the toggle is operator-only.
  """
  def visibility_changeset(account, attrs) do
    account
    |> cast(attrs, [:visibility])
    |> validate_required([:visibility])
    |> validate_inclusion(:visibility, [:private, :public])
  end

  @s3_fields [:s3_bucket_name, :s3_access_key_id, :s3_secret_access_key, :s3_region, :s3_endpoint]

  def s3_storage_changeset(account, attrs) do
    account
    |> cast(attrs, @s3_fields)
    |> validate_s3_configuration()
  end

  def custom_s3_storage_configured?(%__MODULE__{
        s3_bucket_name: bucket,
        s3_access_key_id: access_key,
        s3_secret_access_key: secret_key
      })
      when not is_nil(bucket) and not is_nil(access_key) and not is_nil(secret_key), do: true

  def custom_s3_storage_configured?(_account), do: false

  defp validate_s3_configuration(changeset) do
    bucket_name = get_field(changeset, :s3_bucket_name)
    access_key_id = get_field(changeset, :s3_access_key_id)
    secret_access_key = get_field(changeset, :s3_secret_access_key)

    has_any_s3_field? =
      Enum.any?([bucket_name, access_key_id, secret_access_key], &(not is_nil(&1)))

    if has_any_s3_field? do
      changeset
      |> validate_required([:s3_bucket_name, :s3_access_key_id, :s3_secret_access_key],
        message: "is required when configuring custom S3 storage"
      )
      |> validate_length(:s3_bucket_name, min: 3, max: 63)
      |> validate_format(:s3_bucket_name, ~r/^[a-z0-9][a-z0-9.-]*[a-z0-9]$/,
        message: "must be a valid S3 bucket name (lowercase letters, numbers, hyphens, and periods)"
      )
      |> validate_s3_endpoint()
    else
      changeset
    end
  end

  defp validate_s3_endpoint(changeset) do
    case get_field(changeset, :s3_endpoint) do
      nil ->
        changeset

      endpoint ->
        case URI.parse(endpoint) do
          %URI{scheme: scheme, host: host} when scheme in ["http", "https"] and not is_nil(host) ->
            changeset

          _ ->
            add_error(changeset, :s3_endpoint, "must be a valid URL with http or https scheme")
        end
    end
  end

  defp validate_handle(changeset) do
    changeset
    |> validate_format(:name, ~r/^[a-zA-Z0-9-]+$/, message: "must contain only alphanumeric characters")
    |> validate_format(:name, ~r/^[a-zA-Z0-9](?:.*[a-zA-Z0-9])?$/s, message: "must start and end with a letter or number")
    |> validate_format(:name, ~r/^(?!.*-(?:staging|canary)$)/i, message: "must not end in -staging or -canary")
    |> validate_length(:name, min: 1, max: 32)
    |> validate_exclusion(:name, Environment.blocked_account_handles())
    |> unique_constraint(:name, name: "index_accounts_on_name")
    |> unique_constraint(:name, name: "accounts_name_reserved", message: "is reserved by another account")
    # The database copies the handle of a person's account to their username.
    |> unique_constraint(:name, name: "users_username_index", message: "is reserved by another account")
    |> unique_constraint(:name, name: "accounts_kura_tenant_id_index", message: "is reserved by another account")
  end
end
