defmodule Tuist.MCP.Components.Tools.UpdateTestCase do
  @moduledoc """
  Update mutable fields on a test case. Supports changing `state` between `enabled`, `muted`, and `skipped`, and toggling `is_flaky`.
  """

  use Tuist.MCP.Tool,
    name: "update_test_case",
    title: "Update Test Case",
    read_only_hint: false,
    open_world_hint: true,
    destructive_hint: true,
    schema: %{
      "type" => "object",
      "properties" => %{
        "test_case_id" => %{
          "type" => "string",
          "description" => "The ID of the test case. Required when not using identifier lookup."
        },
        "account_handle" => %{
          "type" => "string",
          "description" => "The account handle (organization or user). Required for identifier lookup."
        },
        "project_handle" => %{
          "type" => "string",
          "description" =>
            "Project segment of the dashboard path /{account_handle}/{project_handle}. Required for identifier lookup."
        },
        "identifier" => %{
          "type" => "string",
          "description" =>
            "Test case identifier in Module/Suite/TestCase or Module/TestCase format. " <>
              "A nested Swift Testing suite is its whole path (Module/Outer/Inner/TestCase); " <>
              "a `/` or `%` inside the module or test name can be percent-encoded (%2F, %25). " <>
              "Required when not using test_case_id. Must be combined with account_handle and project_handle."
        },
        "state" => %{
          "type" => "string",
          "enum" => ["enabled", "muted", "skipped"],
          "description" => "The new state of the test case."
        },
        "is_flaky" => %{
          "type" => "boolean",
          "description" => "Whether to mark the test case as flaky."
        }
      }
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "id" => %{"type" => "string"},
        "name" => %{"type" => "string"},
        "module_name" => %{"type" => "string"},
        "suite_name" => %{"type" => "string"},
        "is_flaky" => %{"type" => "boolean"},
        "state" => %{"type" => "string"}
      },
      "required" => ["id", "name", "module_name", "suite_name", "is_flaky", "state"],
      "additionalProperties" => false
    }

  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.User
  alias Tuist.MCP.Authorization
  alias Tuist.MCP.Tool, as: MCPTool
  alias Tuist.Projects.Project
  alias Tuist.Tests

  @authorization_action :update
  @authorization_category :test

  @impl EMCP.Tool
  def description,
    do:
      "Update mutable fields on a test case. Supports changing `state` between `enabled`, `muted`, and `skipped`, and toggling `is_flaky`. A change can dispatch a test-case event to webhook endpoints configured by the account, including external services."

  @impl EMCP.Tool
  def call(conn, args) do
    case extract_update_attrs(args) do
      {:ok, attrs} -> resolve_and_update(conn, args, attrs)
      {:error, message} -> EMCP.Tool.error(message)
    end
  end

  defp resolve_and_update(conn, %{"test_case_id" => test_case_id} = _args, attrs) when is_binary(test_case_id) do
    case MCPTool.load_and_authorize(
           Tests.get_test_case_by_id(test_case_id),
           conn.assigns,
           @authorization_action,
           @authorization_category,
           "Test case not found: #{test_case_id}"
         ) do
      {:ok, _test_case, project} -> apply_update(conn, project, test_case_id, attrs)
      {:error, message} -> EMCP.Tool.error(message)
    end
  end

  defp resolve_and_update(conn, %{"identifier" => identifier} = args, attrs) when is_binary(identifier) do
    with {:ok, {module_name, suite_name, name}} <- parse_identifier(identifier),
         {:ok, project} <-
           MCPTool.resolve_and_authorize_project(
             args,
             conn.assigns,
             @authorization_action,
             @authorization_category
           ),
         {:ok, test_case} <- find_test_case_by_name(project.id, module_name, suite_name, name) do
      apply_update(conn, project, test_case.id, attrs)
    else
      {:error, message} -> EMCP.Tool.error(message)
    end
  end

  defp resolve_and_update(_conn, _args, _attrs) do
    EMCP.Tool.error("Provide either test_case_id, or identifier with account_handle and project_handle.")
  end

  defp apply_update(conn, project, test_case_id, attrs) do
    subject = Authorization.authenticated_subject(conn.assigns)
    credential = Tuist.Authentication.credential_label(subject)

    Tests.log_quarantine_refusal(subject, project, attrs, fn ->
      Authorization.authorize_request(conn.assigns, :quarantine, project, @authorization_category)
    end)

    actor_user_id =
      case subject do
        %User{id: id} -> id
        %AuthenticatedAccount{issued_by: %User{id: id}} -> id
        _ -> nil
      end

    case Tests.update_test_case(test_case_id, attrs,
           actor_id: subject_account_id(subject),
           actor_user_id: actor_user_id,
           credential: credential
         ) do
      {:ok, updated} -> MCPTool.json_response(reply_payload(updated), __MODULE__)
      {:error, :not_found} -> EMCP.Tool.error("Test case not found: #{test_case_id}")
    end
  end

  defp subject_account_id(%User{account: %{id: id}}), do: id
  defp subject_account_id(%Project{account: %{id: id}}), do: id
  defp subject_account_id(%AuthenticatedAccount{account: %{id: id}}), do: id
  defp subject_account_id(_), do: nil

  defp extract_update_attrs(args) do
    with {:ok, attrs} <- maybe_put_state(%{}, args),
         {:ok, attrs} <- maybe_put_is_flaky(attrs, args) do
      if map_size(attrs) == 0 do
        {:error, "Provide at least one of `state` or `is_flaky`."}
      else
        {:ok, attrs}
      end
    end
  end

  defp maybe_put_state(attrs, %{"state" => state}) when state in ["enabled", "muted", "skipped"],
    do: {:ok, Map.put(attrs, :state, state)}

  defp maybe_put_state(_attrs, %{"state" => _invalid}),
    do: {:error, "`state` must be one of `enabled`, `muted`, or `skipped`."}

  defp maybe_put_state(attrs, _args), do: {:ok, attrs}

  defp maybe_put_is_flaky(attrs, %{"is_flaky" => is_flaky}) when is_boolean(is_flaky),
    do: {:ok, Map.put(attrs, :is_flaky, is_flaky)}

  defp maybe_put_is_flaky(_attrs, %{"is_flaky" => _invalid}), do: {:error, "`is_flaky` must be a boolean."}
  defp maybe_put_is_flaky(attrs, _args), do: {:ok, attrs}

  # The module is the first part and the test the last; everything between is
  # the suite, since a nested Swift Testing suite is recorded as `Outer/Inner`.
  # A part can percent-encode a `/` or `%` it holds, as tuist_ex does for Mix
  # describe names such as `create_order/2`.
  defp parse_identifier(identifier) do
    case identifier |> String.split("/") |> Enum.map(&decode_identifier_part/1) do
      [module_name, name] -> {:ok, {module_name, nil, name}}
      [module_name | [_, _ | _] = rest] -> {:ok, {module_name, rest |> Enum.drop(-1) |> Enum.join("/"), List.last(rest)}}
      _ -> {:error, "Invalid identifier format. Use Module/Suite/TestCase or Module/TestCase."}
    end
  end

  defp decode_identifier_part(part), do: Regex.replace(~r/%2F|%25/i, part, &if(&1 == "%25", do: "%", else: "/"))

  defp find_test_case_by_name(project_id, module_name, suite_name, name) do
    filters =
      [
        %{field: :module_name, op: :==, value: module_name},
        %{field: :name, op: :==, value: name}
      ] ++ if(suite_name, do: [%{field: :suite_name, op: :==, value: suite_name}], else: [])

    {test_cases, _meta} =
      Tests.list_test_cases(project_id, %{
        filters: filters,
        page: 1,
        page_size: 1
      })

    case test_cases do
      [test_case | _] -> {:ok, test_case}
      [] -> {:error, "Test case not found: #{module_name}/#{suite_name || name}"}
    end
  end

  defp reply_payload(test_case) do
    %{
      id: test_case.id,
      name: test_case.name,
      module_name: test_case.module_name,
      suite_name: test_case.suite_name,
      is_flaky: test_case.is_flaky,
      state: test_case.state || "enabled"
    }
  end
end
