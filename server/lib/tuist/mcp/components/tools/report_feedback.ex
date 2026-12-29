defmodule Tuist.MCP.Components.Tools.ReportFeedback do
  @moduledoc """
  Lets agents report Tuist bugs and feature requests on the user's behalf.
  """

  use Tuist.MCP.Tool,
    name: "report_feedback",
    title: "Report Feedback",
    read_only_hint: false,
    open_world_hint: true,
    schema: %{
      "type" => "object",
      "properties" => %{
        "tool_name" => %{
          "type" => "string",
          "pattern" => "^[a-z0-9_]{1,100}$",
          "description" => "The Tuist MCP tool or prompt the feedback is about, if any."
        },
        "account_handle" => %{
          "type" => "string",
          "maxLength" => 100,
          "description" => "The affected Tuist organization or personal account, if relevant."
        },
        "project_handle" => %{
          "type" => "string",
          "maxLength" => 100,
          "description" => "The affected Tuist project, if relevant. Requires account_handle."
        },
        "category" => %{
          "type" => "string",
          "enum" => [
            "bug",
            "feature_request",
            "unexpected_result",
            "error",
            "missing_data",
            "missing_capability",
            "unclear_description",
            "other"
          ],
          "description" =>
            "Use feature_request for a new capability and bug for broken behavior, or a more specific category."
        },
        # Leave room for the three existing 3,000-character fields and labels in Atlas's 10,000-character body.
        "intended_outcome" => %{
          "type" => "string",
          "maxLength" => 450,
          "description" => "What the user was trying to accomplish, independent of any proposed solution."
        },
        "why_it_matters" => %{
          "type" => "string",
          "maxLength" => 450,
          "description" => "How the problem affects the user's work or what the requested feature would enable."
        },
        "expected" => %{
          "type" => "string",
          "minLength" => 1,
          "maxLength" => 3000,
          "description" => "What you expected to happen or to be able to do."
        },
        "actual" => %{
          "type" => "string",
          "minLength" => 1,
          "maxLength" => 3000,
          "description" => "What happened, or the current limitation or workaround for a feature request."
        },
        "suggestion" => %{
          "type" => "string",
          "maxLength" => 3000,
          "description" => "A proposed change to Tuist, if known."
        }
      },
      "required" => ["category", "expected", "actual"],
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "feedback_id" => %{"type" => "string"}
      },
      "required" => ["feedback_id"],
      "additionalProperties" => false
    }

  alias Tuist.MCP.Feedback

  @impl EMCP.Tool
  def description do
    "Report bugs or feature requests for any part of Tuist, including the CLI, dashboard, API, and MCP tools or prompts. " <>
      "Name the affected product or workflow and include the user's goal and why it matters when known. " <>
      "Do not report mistakes in your own arguments or missing permissions. " <>
      "Show the user the proposed report and send it only once they agree. Send one report per distinct issue. " <>
      "This opens a conversation with Tuist support, who may reply to the user by email. " <>
      "Do not include source code, secrets, or personal data."
  end

  # OAuth and claimed auth.md sessions authenticate as an account subject and
  # carry the user who authorized them in `current_user`. Unclaimed agent
  # registrations never get a `current_user`, so they cannot report.
  def execute(conn, arguments) do
    Feedback.report(arguments, conn.assigns[:current_user])
  end
end
