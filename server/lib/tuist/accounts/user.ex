defmodule Tuist.Accounts.User do
  @moduledoc ~S"""
  A module that represents the user table.
  """
  use Ecto.Schema
  use Gettext, backend: TuistWeb.Gettext

  import Ecto.Changeset

  alias Tuist.Accounts.Account
  alias Tuist.Accounts.DeviceCode
  alias Tuist.Accounts.Oauth2Identity
  alias Tuist.Accounts.Organization
  alias Tuist.Accounts.SignupEvaluation
  alias Tuist.Accounts.User
  alias Tuist.Accounts.UserRole
  alias Tuist.Projects.Project

  @valid_email_regex ~r/^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$/

  schema "users" do
    field :email, :string
    field :username, :string
    # The ID that credits the person in login tokens and "ran by" records: the
    # ID of the account they signed up with, whoever that account belongs to
    # now, or nobody's.
    field :identity_id, :integer
    field :password, :string, virtual: true
    field :encrypted_password, :string, default: ""
    field :confirmed_at, :naive_datetime
    field :email_verified_at, :utc_datetime
    field :last_sign_in_at, :naive_datetime
    field :preferred_locale, :string
    field :active, :boolean, default: true
    field :disabled_at, :utc_datetime
    # See `Tuist.Accounts.revoke_user_api_credentials/1`.
    field :credentials_revoked_at, :utc_datetime
    # Operator access grant claims (verified, from ops.tuist.dev),
    # attached per-request by TuistWeb.OperatorGrant. Never persisted
    # or cast; nil = no grant = fail closed.
    field :operator_grant, :map, virtual: true
    # Organization roles resolved up front by callers that check membership
    # against many resources in a row (resolving cache grants walks every
    # accessible project). Maps organization id to the role names the user holds
    # there. Never persisted or cast; nil = not resolved = read it per check.
    field :organization_roles, :map, virtual: true
    # Set with `organization_roles`: maps `{organization_id, role_name}` to the
    # permission keys the organization's row for that role grants (nil without
    # a row).
    field :organization_role_permissions, :map, virtual: true
    belongs_to :last_visited_project, Project, foreign_key: :last_visited_project_id
    # The organization whose SCIM provisioning created the account, if any.
    belongs_to :provisioned_by_organization, Organization, foreign_key: :provisioned_by_organization_id
    # Set when what shows that nobody proved a SCIM-created account's address
    # goes away: SCIM renamed the account, which may hold a password hash and
    # identities from its earlier address, or its organization was deleted. See
    # `Tuist.Accounts.record_mailbox_proof/1`.
    field :scim_address_unproven, :boolean, default: false

    has_one(:account, Account, foreign_key: :user_id, on_delete: :delete_all)
    has_one(:signup_evaluation, SignupEvaluation)
    has_many(:oauth2_identities, Oauth2Identity, foreign_key: :user_id, on_delete: :delete_all)
    has_many(:user_roles, UserRole, foreign_key: :user_id, on_delete: :delete_all)
    has_many(:device_codes, DeviceCode, on_delete: :delete_all)
    # credo:disable-for-next-line Credo.Checks.TimestampsType
    timestamps(inserted_at: :created_at)
  end

  def create_user_changeset(user, attrs) do
    user
    |> cast(attrs, [
      :email,
      :password,
      :encrypted_password,
      :confirmed_at,
      :created_at,
      :provisioned_by_organization_id,
      :email_verified_at
    ])
    |> update_change(:email, &String.downcase/1)
    |> validate_required([:email])
    |> validate_format(:email, @valid_email_regex, message: "must be a valid email address")
    |> validate_password_strength()
    |> encrypt_password()
    |> unique_constraint(:email, name: "index_users_on_email")
  end

  defp encrypt_password(changeset) do
    case changeset do
      %Ecto.Changeset{valid?: true, changes: _changes} ->
        password_to_hash =
          "#{get_change(changeset, :password)}#{Tuist.Environment.secret_key_password()}"

        changeset
        |> put_change(:encrypted_password, Bcrypt.hash_pwd_salt(password_to_hash))
        |> delete_change(:password)

      _ ->
        changeset
    end
  end

  @doc """
  Verifies the password.

  If there is no user or the user doesn't have a password, we call
  `Bcrypt.no_user_verify/0` to avoid timing attacks.
  """
  def valid_password?(%User{encrypted_password: encrypted_password}, password)
      when is_binary(encrypted_password) and byte_size(password) > 0 do
    Bcrypt.verify_pass(
      password <> Tuist.Environment.secret_key_password(),
      encrypted_password
    )
  end

  def valid_password?(_, _) do
    Bcrypt.no_user_verify()
    false
  end

  @doc """
  Whether someone set a password for the user. Accounts created without one,
  for example through SCIM or an identity provider, store the hash of the
  empty password.
  """
  def password_set?(%User{encrypted_password: encrypted_password})
      when is_binary(encrypted_password) and encrypted_password != "" do
    not Bcrypt.verify_pass(Tuist.Environment.secret_key_password(), encrypted_password)
  end

  def password_set?(_user), do: false

  @doc """
  A new hash of the empty password, which no sign-in accepts
  (`password_set?/1`). Its salt makes it differ from any earlier value, which
  `Tuist.Accounts.issue_user_credential/2` relies on.
  """
  def unset_password_hash, do: Bcrypt.hash_pwd_salt(Tuist.Environment.secret_key_password())

  @doc """
  A user changeset for changing the password.
  """
  def password_changeset(user, attrs) do
    user
    |> cast(attrs, [:password])
    |> validate_required([:password])
    |> validate_password_strength()
    |> validate_confirmation(:password, message: dgettext("dashboard_account", "Passwords don't match"))
    |> encrypt_password()
  end

  def validate_password_strength(changeset) do
    changeset
    |> validate_length(:password, min: 6)
    |> validate_change(:password, fn _field, value ->
      case ZXCVBN.zxcvbn(value) do
        %{score: score} = value when score < 3 ->
          value |> password_strength_to_messages() |> Enum.map(&{:password, &1})

        _ ->
          []
      end
    end)
  end

  defp password_strength_to_messages(%{feedback: feedback}) do
    messages = []

    messages =
      if feedback.warning == "" do
        messages
      else
        messages ++ [feedback.warning]
      end

    messages ++ feedback.suggestions
  end

  @doc """
  Confirms the account by setting `confirmed_at`.
  """
  def confirm_changeset(user) do
    now = NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)
    change(user, confirmed_at: now, email_verified_at: DateTime.truncate(DateTime.utc_now(), :second))
  end

  def active_changeset(user, active) when is_boolean(active) do
    change(user, active: active)
  end

  def email_changeset(user, attrs) do
    user
    |> cast(attrs, [:email])
    |> update_change(:email, &String.downcase/1)
    |> validate_required([:email])
    |> validate_format(:email, @valid_email_regex, message: "must be a valid email address")
    |> unique_constraint(:email, name: "index_users_on_email")
  end

  def preferred_locale_changeset(user, attrs) do
    user
    |> cast(attrs, [:preferred_locale])
    |> validate_inclusion(:preferred_locale, Tuist.Locale.supported_locales())
  end

  def gravatar_url(%__MODULE__{email: email}) do
    email = email |> String.trim() |> String.downcase()
    hash = :md5 |> :crypto.hash(email) |> Base.encode16(case: :lower)
    gravatar_url = "https://www.gravatar.com/avatar/" <> hash

    gravatar_url <> "?d=404"
  end

  def email_valid?(email) do
    String.match?(email, @valid_email_regex)
  end
end
