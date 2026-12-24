defmodule TuistTestSupport.Fixtures.AccountsFixtures do
  @moduledoc false

  import Ecto.Query, only: [from: 2]

  alias Tuist.Accounts
  alias Tuist.Accounts.Account
  alias Tuist.Accounts.Oauth2Identity
  alias Tuist.Accounts.Organization
  alias Tuist.Accounts.Role
  alias Tuist.Accounts.UserRole

  @doc """
  A user access JWT, the credential the CLI sends after `tuist auth login`.
  """
  def user_access_token(user) do
    {:ok, token, _} = Tuist.Authentication.encode_and_sign(user, %{}, token_type: :access, ttl: {1, :hour})
    token
  end

  def user_fixture(opts \\ []) do
    email = Keyword.get(opts, :email, unique_user_email())
    handle = Keyword.get(opts, :handle, handle_from_email(email))

    create_opts =
      [
        password: Keyword.get(opts, :password, valid_user_password()),
        confirmed_at: Keyword.get(opts, :confirmed_at, DateTime.utc_now()),
        email_verified_at: Keyword.get(opts, :email_verified_at),
        created_at: Keyword.get(opts, :created_at, DateTime.utc_now()),
        customer_id: Keyword.get(opts, :customer_id, "#{TuistTestSupport.Utilities.unique_integer()}"),
        setup_billing: Keyword.get(opts, :setup_billing, false),
        current_month_remote_cache_hits_count_updated_at:
          Keyword.get(opts, :current_month_remote_cache_hits_count_updated_at),
        handle: handle
      ]

    {:ok, user} =
      Accounts.create_user(email, create_opts)

    {:ok, account} = Accounts.convert_personal_account_to_organization(user.account)
    user = %{user | account: account}

    put_cache_usage(from(a in Account, where: a.user_id == ^user.id), opts)

    Tuist.Repo.preload(user, Keyword.get(opts, :preload, [:account]))
  end

  @doc """
  A user whose account is not an organization, as sign-up creates them. The other
  fixtures convert it with
  `Tuist.Accounts.convert_personal_account_to_organization/1`.
  """
  def personal_user_fixture(opts \\ []) do
    user = opts |> Keyword.delete(:preload) |> user_fixture()
    organization_id = user.account.organization_id

    Tuist.Repo.update_all(from(a in Account, where: a.id == ^user.account.id), set: [organization_id: nil])

    roles = from(r in Role, where: r.resource_type == "Organization" and r.resource_id == ^organization_id)
    Tuist.Repo.delete_all(from(u in UserRole, where: u.role_id in subquery(from(r in roles, select: r.id))))
    Tuist.Repo.delete_all(roles)
    Tuist.Repo.delete_all(from(o in Organization, where: o.id == ^organization_id))

    Tuist.Repo.preload(user, Keyword.get(opts, :preload, [:account]), force: true)
  end

  def oauth2_identity_fixture(opts \\ []) do
    user = Keyword.get_lazy(opts, :user, fn -> user_fixture() end)
    provider = Keyword.get(opts, :provider, :google)

    # Google records the Workspace it authenticated against as the hosted
    # domain (`hd`); model it from the user's email so an `@tuist.dev` operator
    # fixture lands in the `tuist.dev` Workspace by default.
    provider_organization_id =
      Keyword.get_lazy(opts, :provider_organization_id, fn ->
        if provider == :google, do: email_domain(user.email)
      end)

    {:ok, identity} =
      %Oauth2Identity{}
      |> Oauth2Identity.create_changeset(%{
        provider: provider,
        id_in_provider: Keyword.get(opts, :id_in_provider, "#{provider}-#{TuistTestSupport.Utilities.unique_integer()}"),
        provider_organization_id: provider_organization_id,
        user_id: user.id
      })
      |> Tuist.Repo.insert()

    identity
  end

  defp email_domain(email), do: email |> String.split("@") |> List.last()

  @doc "Adds `permissions` to the organization's `preset` role (`:admin`, `:user` or `:viewer`)."
  def grant_role_permissions(organization, preset, permissions) do
    role = organization |> Accounts.organization_roles() |> Enum.find(&(&1.preset == preset))
    {:ok, role} = Accounts.update_organization_role(role, %{permissions: permissions ++ role.permissions})
    role
  end

  def organization_fixture(opts \\ []) do
    name = Keyword.get(opts, :name, "#{TuistTestSupport.Utilities.unique_integer(6)}")
    creator = Keyword.get_lazy(opts, :creator, fn -> user_fixture() end)
    sso_provider = Keyword.get(opts, :sso_provider)
    sso_organization_id = Keyword.get(opts, :sso_organization_id)
    oauth2_client_id = Keyword.get(opts, :oauth2_client_id)
    oauth2_client_secret = Keyword.get(opts, :oauth2_client_secret)

    oauth2_authorize_url =
      Keyword.get_lazy(opts, :oauth2_authorize_url, fn ->
        if sso_provider == :okta and sso_organization_id,
          do: "https://#{sso_organization_id}/oauth2/v1/authorize"
      end)

    oauth2_token_url =
      Keyword.get_lazy(opts, :oauth2_token_url, fn ->
        if sso_provider == :okta and sso_organization_id,
          do: "https://#{sso_organization_id}/oauth2/v1/token"
      end)

    oauth2_user_info_url =
      Keyword.get_lazy(opts, :oauth2_user_info_url, fn ->
        if sso_provider == :okta and sso_organization_id,
          do: "https://#{sso_organization_id}/oauth2/v1/userinfo"
      end)

    created_at = Keyword.get(opts, :created_at, DateTime.utc_now())

    customer_id =
      Keyword.get(opts, :customer_id, "#{TuistTestSupport.Utilities.unique_integer()}")

    preload = Keyword.get(opts, :preload, [:account])
    setup_billing = Keyword.get(opts, :setup_billing, false)

    {:ok, organization} =
      Accounts.create_organization(%{name: name, creator: creator},
        sso_provider: sso_provider,
        sso_organization_id: sso_organization_id,
        sso_login_domain: Keyword.get(opts, :sso_login_domain),
        sso_login_domain_verification_token: Keyword.get(opts, :sso_login_domain_verification_token),
        sso_login_domain_verified_at: Keyword.get(opts, :sso_login_domain_verified_at),
        sso_automatic_enrollment:
          Keyword.get(opts, :sso_automatic_enrollment, false) and
            not Keyword.get(opts, :existing_sso_configuration, false),
        sso_default_role: Keyword.get(opts, :sso_default_role, "user"),
        oauth2_client_id: oauth2_client_id,
        oauth2_client_secret: oauth2_client_secret,
        oauth2_authorize_url: oauth2_authorize_url,
        oauth2_token_url: oauth2_token_url,
        oauth2_user_info_url: oauth2_user_info_url,
        created_at: created_at,
        customer_id: customer_id,
        setup_billing: setup_billing
      )

    # Existing unverified organizations can retain enabled policies even though
    # new configurations must verify their domain before enabling them.
    organization =
      if Keyword.get(opts, :existing_sso_configuration, false) do
        organization
        |> Ecto.Changeset.change(sso_automatic_enrollment: Keyword.get(opts, :sso_automatic_enrollment, false))
        |> Tuist.Repo.update!()
      else
        organization
      end

    put_cache_usage(from(a in Account, where: a.organization_id == ^organization.id), opts)

    Tuist.Repo.preload(organization, preload)
  end

  defp put_cache_usage(account_query, opts) do
    case Keyword.take(opts, [:current_month_cache_egress_megabytes, :current_month_cache_requests]) do
      [] -> :ok
      usage -> Tuist.Repo.update_all(account_query, set: usage)
    end
  end

  def unique_user_email, do: "#{TuistTestSupport.Utilities.unique_integer(6)}@tuist.io"
  def valid_user_password, do: "hello world!"

  defp handle_from_email(email) do
    email
    |> String.split("@")
    |> List.first()
    |> String.replace(".", "-")
    |> String.replace("_", "-")
    |> String.replace(~r/[^a-zA-Z0-9-]/, "")
    |> String.downcase()
  end

  def valid_user_attributes(attrs \\ %{}) do
    Enum.into(attrs, %{
      email: unique_user_email(),
      password: valid_user_password()
    })
  end

  def extract_user_token(fun) do
    captured_email = fun.(&"[TOKEN]#{&1}[TOKEN]")
    [_, token | _] = String.split(captured_email.html_body, "[TOKEN]")
    token
  end

  def account_fixture do
    user_fixture(preload: [:account]).account
  end

  def account_token_fixture(opts \\ []) do
    account =
      Keyword.get_lazy(opts, :account, fn -> user_fixture(preload: [:account]).account end)

    scopes = Keyword.get(opts, :scopes, ["project:cache:read"])
    name = Keyword.get(opts, :name, "token-#{TuistTestSupport.Utilities.unique_integer()}")
    all_projects = Keyword.get(opts, :all_projects, true)
    project_ids = Keyword.get(opts, :project_ids, [])

    {:ok, {account_token, _}} =
      Accounts.create_account_token(%{
        account: account,
        scopes: scopes,
        name: name,
        all_projects: all_projects,
        project_ids: project_ids
      })

    account_token
  end
end
