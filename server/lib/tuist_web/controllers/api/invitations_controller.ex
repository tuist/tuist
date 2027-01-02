defmodule TuistWeb.API.InvitationsController do
  use OpenApiSpex.ControllerSpecs
  use TuistWeb, :controller

  alias OpenApiSpex.Schema
  alias Tuist.Accounts
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.User
  alias Tuist.Authorization
  alias TuistWeb.API.Schemas.Error
  alias TuistWeb.API.Schemas.Invitation
  alias TuistWeb.Authentication

  plug(TuistWeb.Plugs.CastAndValidate,
    json_render_error_v2: true,
    render_message: TuistWeb.RenderAPIErrorPlug
  )

  tags ["Invitations"]

  operation(:create,
    summary: "Creates an invitation",
    description: "Invites a user with a given email to a given organization.",
    operation_id: "createInvitation",
    parameters: [
      organization_name: [
        in: :path,
        type: :string,
        required: true,
        description: "The name of the organization."
      ]
    ],
    request_body:
      {"Invitation params", "application/json",
       %Schema{
         type: :object,
         properties: %{
           invitee_email: %Schema{
             type: :string,
             description: "The email of the invitee."
           },
           role: %Schema{
             type: :string,
             enum: Accounts.organization_role_names(),
             default: "user",
             description: "The role the invitee gets when they accept the invitation."
           }
         },
         required: [:invitee_email]
       }},
    responses: %{
      ok: {"The user was invited", "application/json", Invitation},
      bad_request: {"The user could not be invited due to a validation error", "application/json", Error},
      not_found: {"The organization was not found", "application/json", Error},
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
      too_many_requests:
        {"The invitation email budget is exhausted; retry after the Retry-After interval", "application/json", Error}
    }
  )

  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  def create(
        %{path_params: %{"organization_name" => organization_name}, body_params: %{invitee_email: invitee_email} = body} =
          conn,
        _params
      ) do
    subject = Authentication.authenticated_subject(conn)
    role = Map.get(body, :role, "user")
    inviter = inviter_from_subject(subject)

    organization = Accounts.get_organization_by_handle(organization_name)

    invitee_email_valid? = User.email_valid?(invitee_email)

    invitee =
      case Accounts.get_user_by_email(invitee_email) do
        {:ok, user} -> user
        {:error, :not_found} -> nil
      end

    cond do
      is_nil(organization) ->
        conn
        |> put_status(:not_found)
        |> json(%{message: "Organization #{organization_name} was not found."})

      not may_invite?(subject, role, organization.account) ->
        conn
        |> put_status(:forbidden)
        |> json(%{message: "The authenticated subject is not authorized to perform this action"})

      is_nil(inviter) ->
        conn
        |> put_status(:forbidden)
        |> json(%{message: "The authenticated subject is not authorized to perform this action"})

      # An account token outlives its creator's role, but the invitation it
      # sends in their name couldn't be accepted.
      not may_invite?(inviter, role, organization.account) ->
        conn
        |> put_status(:forbidden)
        |> json(%{message: "The creator of the token is no longer allowed to invite someone with this role."})

      !is_nil(
        Accounts.get_invitation_by_invitee_email_and_organization(
          invitee_email,
          organization
        )
      ) ->
        conn
        |> put_status(:bad_request)
        |> json(%{message: "The user is already invited to the organization."})

      !is_nil(invitee) and Accounts.belongs_to_organization?(invitee, organization) ->
        conn
        |> put_status(:bad_request)
        |> json(%{message: "The user is already a member of the organization."})

      not invitee_email_valid? ->
        conn
        |> put_status(:bad_request)
        |> json(%{message: "The invitee email address is not a valid email address."})

      true ->
        result =
          Accounts.invite_user_to_organization(
            invitee_email,
            %{
              inviter: inviter,
              to: organization,
              url: &url(~p"/auth/invitations/#{&1}")
            },
            role: String.to_existing_atom(role)
          )

        case result do
          {:ok, invitation} ->
            conn
            |> put_status(:ok)
            |> json(%{
              id: invitation.id,
              invitee_email: invitation.invitee_email,
              inviter: %{
                id: inviter.id,
                email: inviter.email,
                name: Accounts.member_reference(inviter)
              },
              token: invitation.token,
              organization_id: invitation.organization_id,
              role: invitation.role
            })

          {:error, changeset} ->
            case changeset.errors[:invitee_email] do
              {message, [validation: :rate_limit, retry_after: retry_after]} ->
                conn
                |> put_resp_header("retry-after", to_string(retry_after))
                |> put_status(:too_many_requests)
                |> json(%{message: message})

              _ ->
                conn |> put_status(:bad_request) |> json(%{message: "The invitation could not be created."})
            end
        end
    end
  end

  operation(:delete,
    summary: "Cancels an invitation",
    description: "Cancels an invitation for a given invitee email and an organization.",
    operation_id: "cancelInvitation",
    parameters: [
      organization_name: [
        in: :path,
        type: :string,
        required: true,
        description: "The name of the organization."
      ]
    ],
    request_body:
      {"Invitation params", "application/json",
       %Schema{
         type: :object,
         properties: %{
           invitee_email: %Schema{
             type: :string,
             description: "The email of the invitee."
           }
         },
         required: [:invitee_email]
       }},
    responses: %{
      no_content: "The invitation was cancelled",
      not_found:
        {"The invitation with the given invitee email and organization name was not found", "application/json", Error},
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error}
    }
  )

  def delete(
        %{path_params: %{"organization_name" => organization_name}, body_params: %{invitee_email: invitee_email}} = conn,
        _params
      ) do
    subject = Authentication.authenticated_subject(conn)

    organization = Accounts.get_organization_by_handle(organization_name)

    invitation =
      if is_nil(organization) do
        nil
      else
        Accounts.get_invitation_by_invitee_email_and_organization(
          invitee_email,
          organization
        )
      end

    cond do
      is_nil(invitation) ->
        conn
        |> put_status(:not_found)
        |> json(%{
          message: "The invitation with the given invitee email and organization name was not found"
        })

      Authorization.authorize(:invitation_delete, subject, organization.account) != :ok ->
        conn
        |> put_status(:forbidden)
        |> json(%{message: "The authenticated subject is not authorized to perform this action"})

      true ->
        Accounts.cancel_invitation(invitation)

        conn
        |> put_status(:no_content)
        |> json(%{})
    end
  end

  defp may_invite?(subject, role, account) do
    Authorization.authorize(:invitation_create, subject, account) == :ok and
      (role != "admin" or Authorization.authorize(:admin_role_assign, subject, account) == :ok)
  end

  defp inviter_from_subject(%User{} = user), do: user
  defp inviter_from_subject(%AuthenticatedAccount{issued_by: %User{} = user}), do: user

  defp inviter_from_subject(%AuthenticatedAccount{created_by_user_id: id}) when is_integer(id),
    do: Accounts.get_user_by_id(id)

  defp inviter_from_subject(%AuthenticatedAccount{created_by_account_id: nil}), do: nil

  defp inviter_from_subject(%AuthenticatedAccount{created_by_account_id: created_by_account_id}) do
    case Accounts.get_account_by_id(created_by_account_id) do
      {:ok, %{user_id: user_id}} when not is_nil(user_id) -> Accounts.get_user_by_id(user_id)
      _ -> nil
    end
  end

  defp inviter_from_subject(_subject), do: nil
end
