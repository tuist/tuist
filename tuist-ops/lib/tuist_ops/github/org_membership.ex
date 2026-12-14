defmodule TuistOps.GitHub.OrgMembership do
  @moduledoc """
  Reads and changes a user's role in the GitHub organization that owns
  `Environment.github_repository/0`. Backs GitHub admin elevations:
  approval promotes the member to `admin` (organization owner) and the
  revert demotes them back to `member`.

  Requires the GitHub App installation to hold the organization
  "Members" permission with read and write access.
  """

  alias TuistOps.Environment
  alias TuistOps.GitHub.API

  @github_api_url "https://api.github.com"
  @per_page 100

  @doc """
  Returns `{:ok, %{state: state, role: role, user_id: user_id}}` for
  `login`'s membership, where `state` is `"active"` or `"pending"`,
  `role` is `"admin"` or `"member"`, and `user_id` is the account's
  numeric GitHub id. Returns `{:error, :not_member}` when the login is not part
  of the organization.
  """
  def membership(login) when is_binary(login) do
    with {:ok, headers} <- API.headers() do
      login
      |> membership_url()
      |> Req.get(headers: headers)
      |> handle_membership()
    end
  end

  @doc """
  Sets `login`'s organization role to `role` (`"admin"` or `"member"`).
  For an existing active member the change is immediate.
  """
  def set_role(login, role) when is_binary(login) and role in ["admin", "member"] do
    with {:ok, headers} <- API.headers() do
      login
      |> membership_url()
      |> Req.put(headers: headers, body: JSON.encode!(%{role: role}))
      |> handle_membership()
    end
  end

  def organization do
    Environment.github_repository()
    |> String.split("/", parts: 2)
    |> hd()
  end

  @doc """
  Returns `{:ok, login}` with the current login of the organization
  owner whose numeric GitHub id is `user_id`, or `{:error, :not_admin}`
  when no owner has that id. Logins can be renamed; the id cannot.
  """
  def admin_login(user_id) when is_integer(user_id) do
    with {:ok, headers} <- API.headers() do
      find_admin_login(headers, user_id, 1)
    end
  end

  @doc """
  Returns `{:ok, login}` with the current login of the GitHub account
  whose numeric id is `user_id`, or `{:error, :not_found}` when GitHub
  does not show it (deleted or suspended).
  """
  def login_for_user_id(user_id) when is_integer(user_id) do
    with {:ok, headers} <- API.headers() do
      case Req.get("#{@github_api_url}/user/#{user_id}", headers: headers) do
        {:ok, %Req.Response{status: 200, body: %{"id" => ^user_id, "login" => login}}}
        when is_binary(login) ->
          {:ok, login}

        {:ok, %Req.Response{status: 404}} ->
          {:error, :not_found}

        {:ok, %Req.Response{status: status, body: body}} ->
          {:error, {:github_status, status, body}}

        {:error, reason} ->
          {:error, {:github_error, reason}}
      end
    end
  end

  defp find_admin_login(headers, user_id, page) do
    "#{@github_api_url}/orgs/#{organization()}/members"
    |> Req.get(headers: headers, params: [role: "admin", per_page: @per_page, page: page])
    |> case do
      {:ok, %Req.Response{status: 200, body: members}} when is_list(members) ->
        case Enum.find(members, &match?(%{"id" => ^user_id}, &1)) do
          %{"login" => login} when is_binary(login) -> {:ok, login}
          nil when length(members) < @per_page -> {:error, :not_admin}
          nil -> find_admin_login(headers, user_id, page + 1)
        end

      {:ok, %Req.Response{status: status, body: body}} ->
        {:error, {:github_status, status, body}}

      {:error, reason} ->
        {:error, {:github_error, reason}}
    end
  end

  defp membership_url(login) do
    "#{@github_api_url}/orgs/#{organization()}/memberships/#{URI.encode(login, &URI.char_unreserved?/1)}"
  end

  defp handle_membership(
         {:ok, %Req.Response{status: 200, body: %{"state" => state, "role" => role} = body}}
       ) do
    {:ok, %{state: state, role: role, user_id: get_in(body, ["user", "id"])}}
  end

  defp handle_membership({:ok, %Req.Response{status: 404}}), do: {:error, :not_member}

  defp handle_membership({:ok, %Req.Response{status: status, body: body}}) do
    {:error, {:github_status, status, body}}
  end

  defp handle_membership({:error, reason}), do: {:error, {:github_error, reason}}
end
