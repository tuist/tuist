defmodule TuistWeb.API.OrganizationsController do
  use OpenApiSpex.ControllerSpecs
  use TuistWeb, :controller

  alias OpenApiSpex.Schema
  alias Tuist.Accounts
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.User
  alias Tuist.Authorization
  alias Tuist.Billing
  alias Tuist.Billing.UsagePricing
  alias Tuist.OAuth.Clients
  alias Tuist.Runners.Allowance
  alias TuistWeb.API.Schemas.Error
  alias TuistWeb.API.Schemas.Organization
  alias TuistWeb.API.Schemas.OrganizationMember
  alias TuistWeb.API.Schemas.OrganizationUsage
  alias TuistWeb.Authentication

  @last_admin_message "The organization needs at least one admin. Make another member an admin first."
  @admin_required_message "Only an admin can change another admin's role or remove them."
  @account_owner_message "The organization is this person's own account, so they always administer it."

  plug(TuistWeb.Plugs.CastAndValidate,
    json_render_error_v2: true,
    render_message: TuistWeb.RenderAPIErrorPlug
  )

  tags(["Organizations"])

  operation(:index,
    summary: "Lists the organizations",
    description: "Returns all the organizations the authenticated subject is part of.",
    parameters: [],
    operation_id: "listOrganizations",
    responses: %{
      ok:
        {"The list of organizations", "application/json",
         %Schema{
           title: "OrganizationList",
           description: "The list of organizations the authenticated subject is part of.",
           type: :object,
           properties: %{
             organizations: %Schema{
               type: :array,
               items: Organization
             }
           },
           required: [:organizations]
         }},
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error}
    }
  )

  def index(conn, _params) do
    organization_accounts =
      case Authentication.current_user(conn) || Authentication.oauth_user(conn) do
        %User{} = user ->
          Accounts.get_user_organization_accounts(user)

        _ ->
          case conn
               |> Authentication.authenticated_subject_account()
               |> Tuist.Repo.preload(:organization) do
            %{organization: %{} = organization} = account ->
              [%{organization: organization, account: account}]

            _ ->
              []
          end
      end

    organizations =
      Enum.map(
        organization_accounts,
        &%{
          id: &1.organization.id,
          name: &1.account.name,
          plan: Billing.effective_plan(&1.account),
          # We don't display in the CLI members and invitations when showing a list of organizations.
          # We keep these fields for backwards compatibility but should remove in the future.
          members: [],
          invitations: []
        }
      )

    json(conn, %{organizations: organizations})
  end

  operation(:create,
    summary: "Creates an organization",
    description: "Creates an organization with the given name.",
    operation_id: "createOrganization",
    request_body:
      {"Organization params", "application/json",
       %Schema{
         type: :object,
         properties: %{
           name: %Schema{
             type: :string,
             description: "The name of the organization that should be created."
           }
         },
         required: [:name]
       }},
    responses: %{
      ok: {"The organization was created", "application/json", Organization},
      bad_request: {"The organization could not be created due to a validation error", "application/json", Error}
    }
  )

  def create(%{body_params: %{name: organization_name}} = conn, _params) do
    user = Authentication.current_user(conn) || oauth_organization_creator(conn)
    existing_account = Accounts.get_account_by_handle(organization_name)

    cond do
      is_nil(user) ->
        conn
        |> put_status(:forbidden)
        |> json(%{message: "The authenticated subject is not authorized to perform this action"})

      String.contains?(organization_name, ".") ->
        conn
        |> put_status(:bad_request)
        |> json(%{
          message:
            "Organization name can't contain a dot. Please use a different name, such as #{String.replace(organization_name, ".", "-")}."
        })

      is_nil(existing_account) ->
        create_organization(conn, organization_name, user)

      true ->
        conn
        |> put_status(:bad_request)
        |> json(%{
          message: "A user or organization with the handle #{organization_name} already exists"
        })
    end
  end

  # An OAuth grant with `account:organizations:write`, which only clients
  # authorized for it can get (the Luft server), creates organizations for the
  # user who signed in.
  defp oauth_organization_creator(conn) do
    with %AuthenticatedAccount{scopes: scopes} <- Authentication.authenticated_subject(conn),
         true <- Clients.organizations_write_scope() in scopes do
      Authentication.oauth_user(conn)
    else
      _ -> nil
    end
  end

  defp create_organization(conn, organization_name, user) do
    case Accounts.create_organization(%{name: organization_name, creator: user}) do
      {:ok, organization} ->
        Tuist.Analytics.organization_create(organization_name, user)

        conn
        |> put_status(:ok)
        |> json(%{
          id: organization.id,
          name: organization_name,
          plan: Billing.effective_plan(organization.account),
          members: [],
          invitations: []
        })

      {:error, changeset} ->
        message =
          changeset
          |> Ecto.Changeset.traverse_errors(fn {message, _opts} -> message end)
          |> Enum.flat_map(fn {_key, value} -> value end)
          |> Enum.join(", ")

        conn
        |> put_status(:bad_request)
        |> json(%{
          message: "Organization #{message}"
        })
    end
  end

  operation(:delete,
    summary: "Deletes an organization",
    description: "Deletes the organization with the given name.",
    operation_id: "deleteOrganization",
    deprecated: true,
    parameters: [
      organization_name: [
        in: :path,
        type: :string,
        required: true,
        description: "The name of the organization to delete."
      ]
    ],
    responses: %{
      no_content: "The organization was deleted",
      not_found: {"The organization with the given name was not found", "application/json", Error},
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error}
    }
  )

  def delete(%{path_params: %{"organization_name" => organization_name}} = conn, _params) do
    organization = Accounts.get_organization_by_handle(organization_name)

    user = Authentication.current_user(conn)

    cond do
      is_nil(organization) ->
        conn
        |> put_status(:not_found)
        |> json(%{message: "Organization #{organization_name} not found."})

      Authorization.authorize(:organization_delete, user, organization.account) != :ok or
          Accounts.delete_workspace(organization.account, user, :organization_delete) != :ok ->
        conn
        |> put_status(:forbidden)
        |> json(%{message: "The authenticated subject is not authorized to perform this action"})

      true ->
        conn
        |> put_status(:no_content)
        |> json(%{})
    end
  end

  operation(:show,
    summary: "Shows an organization",
    description: "Returns the organization with the given identifier.",
    operation_id: "showOrganization",
    parameters: [
      organization_name: [
        in: :path,
        type: :string,
        required: true,
        description: "The name of the organization to show."
      ]
    ],
    responses: %{
      ok: {"The organization", "application/json", Organization},
      not_found: {"The organization with the given name was not found", "application/json", Error},
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error}
    }
  )

  def show(%{path_params: %{"organization_name" => organization_name}} = conn, _params) do
    organization =
      Accounts.get_organization_by_handle(organization_name)

    subject = Authentication.authenticated_subject(conn)

    cond do
      is_nil(organization) ->
        conn
        |> put_status(:not_found)
        |> json(%{message: "Organization not found"})

      Authorization.authorize(:organization_read, subject, organization.account) != :ok ->
        conn
        |> put_status(:forbidden)
        |> json(%{message: "The authenticated subject is not authorized to perform this action"})

      true ->
        admins =
          organization
          |> Accounts.get_organization_members(:admin)
          |> Enum.map(
            &%{
              id: &1.id,
              email: &1.email,
              name: Accounts.member_reference(&1),
              role: "admin"
            }
          )

        admin_ids = Enum.map(admins, & &1.id)

        users =
          organization
          |> Accounts.get_organization_members(:user)
          |> Enum.filter(fn member ->
            member.id not in admin_ids
          end)
          |> Enum.map(
            &%{
              id: &1.id,
              email: &1.email,
              name: Accounts.member_reference(&1),
              role: "user"
            }
          )

        member_ids = admin_ids ++ Enum.map(users, & &1.id)

        viewers =
          organization
          |> Accounts.get_organization_members(:viewer)
          |> Enum.filter(fn member ->
            member.id not in member_ids
          end)
          |> Enum.map(
            &%{
              id: &1.id,
              email: &1.email,
              name: Accounts.member_reference(&1),
              role: "viewer"
            }
          )

        json(conn, %{
          id: organization.id,
          name: organization_name,
          plan: Billing.effective_plan(organization.account),
          members: admins ++ users ++ viewers,
          sso_provider: organization.sso_provider,
          sso_organization_id: organization.sso_organization_id,
          sso_enforced: organization.sso_enforced,
          invitations: invitations(organization, subject)
        })
    end
  end

  defp invitations(organization, subject) do
    if Authorization.authorize(:invitation_read, subject, organization.account) == :ok do
      may_assign_admin? = Authorization.authorize(:admin_role_assign, subject, organization.account) == :ok

      organization
      |> Tuist.Repo.preload(invitations: [inviter: :account])
      |> Map.fetch!(:invitations)
      |> Enum.map(&serialize_invitation(&1, may_assign_admin?))
    else
      []
    end
  end

  # Whoever holds an Admin invitation's token can accept it, so only those who
  # may make someone an admin see it. Clients require the field to be a string.
  defp serialize_invitation(invitation, may_assign_admin?) do
    %{
      id: invitation.id,
      invitee_email: invitation.invitee_email,
      inviter: %{
        id: invitation.inviter.id,
        email: invitation.inviter.email,
        name: Accounts.member_reference(invitation.inviter)
      },
      token: if(invitation.role != "admin" or may_assign_admin?, do: invitation.token, else: ""),
      organization_id: invitation.organization_id,
      role: invitation.role
    }
  end

  operation(:usage,
    summary: "Shows the usage of an organization",
    description: "Returns the usage of the organization with the given identifier.",
    operation_id: "showOrganizationUsage",
    parameters: [
      organization_name: [
        in: :path,
        type: :string,
        required: true,
        description: "The name of the organization to show."
      ]
    ],
    responses: %{
      ok: {"The organization usage", "application/json", OrganizationUsage},
      not_found: {"The organization with the given name was not found", "application/json", Error},
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error}
    }
  )

  def usage(%{path_params: %{"organization_name" => organization_name}} = conn, _params) do
    organization =
      Accounts.get_organization_by_handle(organization_name)

    user = Authentication.current_user(conn)

    cond do
      is_nil(organization) ->
        conn
        |> put_status(:not_found)
        |> json(%{message: "Organization not found"})

      Authorization.authorize(:billing_usage_read, user, organization.account) != :ok ->
        conn
        |> put_status(:forbidden)
        |> json(%{message: "The authenticated subject is not authorized to perform this action"})

      true ->
        json(conn, usage_response(organization.account))
    end
  end

  defp usage_response(account) do
    {period_start, period_end} = period = hd(Billing.recent_billing_periods(account, 1))
    %{cache: cache, tests: tests} = UsagePricing.period_breakdown(account, period)
    runners = Allowance.period_breakdown(account, period)
    # Only Pro is billed on the cache and test meters: Air is cut off at the
    # allowances, and enterprise and open source terms are flat.
    metered? = Billing.effective_plan(account) == :pro
    cache_charge = if metered?, do: cache.charge.amount, else: 0
    tests_charge = if metered?, do: tests.charge.amount, else: 0

    %{
      current_month_remote_cache_hits: 0,
      period: %{start: iso8601(period_start), end: iso8601(period_end)},
      cache_egress: meter(cache.egress, metered?),
      cache_requests: meter(cache.requests, metered?),
      passing_test_cases: %{
        used: tests.passed,
        included: tests.included,
        billable: tests.billable,
        charge_cents: tests_charge
      },
      runner_minutes: %{
        used: runners.minutes,
        included: runners.free_minutes.macos,
        charge_cents: runners.billed.amount
      },
      estimated_charge_cents: cache_charge + tests_charge + runners.billed.amount
    }
  end

  defp meter(receipt, metered?) do
    %{
      used: receipt.metered,
      included: receipt.included,
      billable: receipt.billable,
      charge_cents: if(metered?, do: receipt.charge.amount, else: 0)
    }
  end

  defp iso8601(datetime), do: datetime |> DateTime.truncate(:second) |> DateTime.to_iso8601()

  operation(:update,
    summary: "Updates an organization",
    description: "Updates an organization with given parameters.",
    operation_id: "updateOrganization",
    parameters: [
      organization_name: [
        in: :path,
        type: :string,
        required: true,
        description: "The name of the organization to update."
      ]
    ],
    request_body:
      {"Organization update params", "application/json",
       %Schema{
         type: :object,
         properties: %{
           sso_provider: %Schema{
             type: :string,
             enum: ["google", "okta", "none"],
             description: "The SSO provider to set up for the organization"
           },
           sso_organization_id: %Schema{
             type: :string,
             description: "The SSO organization ID to be associated with the SSO provider",
             nullable: true
           },
           sso_enforced: %Schema{
             type: :boolean,
             description: "When true, organization members must use SSO and cannot log in with email and password",
             nullable: true
           },
           sso_automatic_enrollment: %Schema{
             type: :boolean,
             description:
               "When true, users authenticated by the configured SSO provider can join automatically. Custom providers also require a verified login email domain.",
             nullable: true
           }
         }
       }},
    responses: %{
      ok: {"The organization", "application/json", Organization},
      not_found: {"The organization with the given name was not found", "application/json", Error},
      bad_request: {"The organization could not be updated due to a validation error", "application/json", Error},
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error}
    }
  )

  def update(
        %{
          path_params: %{"organization_name" => organization_name},
          body_params: %{sso_provider: sso_provider} = body_params
        } = conn,
        _params
      ) do
    organization =
      Accounts.get_organization_by_handle(organization_name)

    user = Authentication.current_user(conn)

    cond do
      is_nil(organization) ->
        conn
        |> put_status(:not_found)
        |> json(%{message: "Organization #{organization_name} was not found."})

      Authorization.authorize(:account_authentication_update, user, organization.account) != :ok ->
        conn
        |> put_status(:forbidden)
        |> json(%{message: "The authenticated subject is not authorized to perform this action."})

      not Accounts.can_manage_sso?(user, organization) ->
        conn
        |> put_status(:forbidden)
        |> json(%{message: "Only #{organization_name} can change single sign-on for their own organization."})

      sso_provider == "none" ->
        {:ok, organization} =
          Accounts.update_organization(
            organization,
            %{
              sso_provider: nil,
              sso_organization_id: nil,
              sso_enforced: false,
              sso_login_domain: nil,
              sso_automatic_enrollment: false,
              oauth2_client_id: nil,
              oauth2_encrypted_client_secret: nil,
              oauth2_client_authentication_method: :client_secret_basic,
              oauth2_authorize_url: nil,
              oauth2_token_url: nil,
              oauth2_user_info_url: nil
            }
          )

        json(conn, %{
          id: organization.id,
          name: organization_name,
          plan: Billing.effective_plan(organization.account),
          sso_provider: organization.sso_provider,
          sso_organization_id: organization.sso_organization_id,
          sso_enforced: organization.sso_enforced,
          sso_automatic_enrollment: organization.sso_automatic_enrollment,
          members: [],
          invitations: []
        })

      is_nil(
        Accounts.find_oauth2_identity(%{user: user, provider: sso_provider_atom(sso_provider)},
          provider_organization_id: body_params.sso_organization_id
        )
      ) ->
        conn
        |> put_status(:bad_request)
        |> json(%{
          message: "Your SSO organization must be the same as the one you are trying to update your organization to."
        })

      true ->
        sso_provider = sso_provider_atom(sso_provider)

        update_organization(%{
          organization: organization,
          sso_provider: sso_provider,
          sso_organization_id: body_params.sso_organization_id,
          sso_enforced: requested_sso_enforced(body_params, organization, sso_provider),
          sso_automatic_enrollment: requested_sso_automatic_enrollment(body_params, organization, sso_provider),
          conn: conn
        })
    end
  end

  defp requested_sso_enforced(%{sso_enforced: value}, _organization, _provider) when is_boolean(value), do: value

  defp requested_sso_enforced(_body_params, organization, provider) do
    organization.sso_provider == provider and organization.sso_enforced
  end

  defp requested_sso_automatic_enrollment(%{sso_automatic_enrollment: value}, _organization, _provider)
       when is_boolean(value), do: value

  defp requested_sso_automatic_enrollment(
         _body_params,
         %{sso_provider: provider, sso_automatic_enrollment: automatic_enrollment},
         provider
       ), do: automatic_enrollment

  defp requested_sso_automatic_enrollment(_body_params, _organization, provider), do: provider == :google

  defp update_organization(%{
         organization: organization,
         sso_provider: sso_provider,
         sso_organization_id: sso_organization_id,
         sso_enforced: sso_enforced,
         sso_automatic_enrollment: sso_automatic_enrollment,
         conn: %Plug.Conn{} = conn
       }) do
    case Accounts.update_organization(
           organization,
           %{
             sso_provider: sso_provider,
             sso_organization_id: sso_organization_id,
             sso_enforced: sso_enforced || false,
             sso_automatic_enrollment: sso_automatic_enrollment
           }
         ) do
      {:ok, organization} ->
        json(conn, %{
          id: organization.id,
          name: organization.account.name,
          plan: Billing.effective_plan(organization.account),
          sso_provider: organization.sso_provider,
          sso_organization_id: organization.sso_organization_id,
          sso_enforced: organization.sso_enforced,
          sso_automatic_enrollment: organization.sso_automatic_enrollment,
          members: [],
          invitations: []
        })

      {:error, %Ecto.Changeset{} = changeset} ->
        message =
          changeset
          |> Ecto.Changeset.traverse_errors(fn {message, _opts} -> message end)
          |> Enum.flat_map(fn {_key, value} -> value end)
          |> hd()

        conn
        |> put_status(:bad_request)
        |> json(%Error{message: message})
    end
  end

  defp sso_provider_atom("google"), do: :google
  defp sso_provider_atom("okta"), do: :okta

  operation(:remove_member,
    summary: "Removes a member from an organization",
    description: "Removes a member with a given username from a given organization",
    operation_id: "removeOrganizationMember",
    parameters: [
      organization_name: [
        in: :path,
        type: :string,
        required: true,
        description: "The name of the organization to remove the member from."
      ],
      user_name: [
        in: :path,
        type: :string,
        required: true,
        description: "The name of the user to remove from the organization."
      ]
    ],
    responses: %{
      no_content: "The member was removed",
      not_found: {"The organization or the user with the given name was not found", "application/json", Error},
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
      bad_request: {"The member could not be removed due to a validation error", "application/json", Error}
    }
  )

  def remove_member(%{path_params: %{"organization_name" => organization_name, "user_name" => user_name}} = conn, _params) do
    organization = Accounts.get_organization_by_handle(organization_name)
    subject = Authentication.authenticated_subject(conn)
    allowed = organization && Authorization.authorize(:member_delete, subject, organization.account) == :ok
    member = allowed && Accounts.resolve_member(organization, user_name)

    cond do
      is_nil(organization) ->
        conn
        |> put_status(:not_found)
        |> json(%{message: "Organization #{organization_name} not found."})

      allowed and is_nil(member) ->
        conn
        |> put_status(:not_found)
        |> json(%{message: "User #{user_name} not found."})

      not allowed ->
        conn
        |> put_status(:forbidden)
        |> json(%{message: "The authenticated subject is not authorized to perform this action"})

      Accounts.belongs_to_organization?(member, organization) ->
        remove_member_from_organization(conn, subject, member, organization)

      true ->
        not_a_member(conn, user_name, organization_name)
    end
  end

  defp remove_member_from_organization(conn, subject, member, organization) do
    case Accounts.remove_user_from_organization(member, organization,
           actor: actor(subject),
           source: :api,
           may_change_admins: may_change_admins?(subject, organization.account)
         ) do
      :ok ->
        conn
        |> put_status(:no_content)
        |> json(%{})

      {:error, reason} ->
        role_error(conn, reason)
    end
  end

  defp not_a_member(conn, user_name, organization_name) do
    conn
    |> put_status(:bad_request)
    |> json(%{
      message: "User #{user_name} is not a member of the organization #{organization_name}"
    })
  end

  operation(:update_member,
    summary: "Updates a member in an organization",
    description: "Updates a member in a given organization",
    operation_id: "updateOrganizationMember",
    parameters: [
      organization_name: [
        in: :path,
        type: :string,
        required: true,
        description: "The name of the organization to update the member in."
      ],
      user_name: [
        in: :path,
        type: :string,
        required: true,
        description: "The name of the user to update in the organization."
      ]
    ],
    request_body:
      {"Member update params", "application/json",
       %Schema{
         type: :object,
         properties: %{
           role: %Schema{
             type: :string,
             enum: Accounts.organization_role_names(),
             description: "The role to update the member to"
           }
         },
         required: [:role]
       }},
    responses: %{
      ok: {"The member was updated", "application/json", OrganizationMember},
      not_found: {"The organization or the user with the given name was not found", "application/json", Error},
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
      bad_request: {"The member could not be updated due to a validation error", "application/json", Error}
    }
  )

  def update_member(
        %{path_params: %{"organization_name" => organization_name, "user_name" => user_name}, body_params: %{role: role}} =
          conn,
        _params
      ) do
    organization = Accounts.get_organization_by_handle(organization_name)
    subject = Authentication.authenticated_subject(conn)
    allowed = organization && may_give_role?(subject, organization.account, role)
    member = allowed && Accounts.resolve_member(organization, user_name)

    cond do
      is_nil(organization) ->
        conn
        |> put_status(:not_found)
        |> json(%{message: "Organization #{organization_name} not found."})

      allowed and is_nil(member) ->
        conn
        |> put_status(:not_found)
        |> json(%{message: "User #{user_name} not found."})

      not allowed ->
        conn
        |> put_status(:forbidden)
        |> json(%{message: "The authenticated subject is not authorized to perform this action"})

      true ->
        add_sso_member(subject, member, organization, role)

        if Accounts.belongs_to_organization?(member, organization) do
          update_member_role(conn, subject, member, organization, role)
        else
          not_a_member(conn, user_name, organization_name)
        end
    end
  end

  defp add_sso_member(subject, member, organization, role) do
    if is_nil(Accounts.get_user_role_in_organization(member, organization)) and
         Accounts.belongs_to_sso_organization?(member, organization) do
      Accounts.add_user_to_organization(member, organization,
        role: String.to_atom(role),
        actor: actor(subject),
        source: :api
      )
    end
  end

  defp may_give_role?(subject, account, role) do
    Authorization.authorize(:member_update, subject, account) == :ok and
      (role != "admin" or may_change_admins?(subject, account))
  end

  defp may_change_admins?(subject, account), do: Authorization.authorize(:admin_role_assign, subject, account) == :ok

  defp update_member_role(conn, subject, member, organization, role) do
    case Accounts.update_user_role_in_organization(member, organization, String.to_atom(role),
           actor: actor(subject),
           source: :api,
           may_change_admins: may_change_admins?(subject, organization.account)
         ) do
      {:ok, _} ->
        json(conn, %{id: member.id, email: member.email, name: Accounts.member_reference(member), role: role})

      {:error, reason} ->
        role_error(conn, reason)
    end
  end

  defp role_error(conn, :admin_required), do: conn |> put_status(:forbidden) |> json(%{message: @admin_required_message})
  defp role_error(conn, :last_admin), do: conn |> put_status(:bad_request) |> json(%{message: @last_admin_message})
  defp role_error(conn, :account_owner), do: conn |> put_status(:bad_request) |> json(%{message: @account_owner_message})

  # The user a membership change is attributed to in the audit log: the
  # signed-in user, or the user a token was issued for.
  defp actor(%User{} = user), do: user
  defp actor(%AuthenticatedAccount{issued_by: %User{} = user}), do: user
  defp actor(_subject), do: nil
end
