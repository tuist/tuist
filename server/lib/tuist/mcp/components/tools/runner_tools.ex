defmodule Tuist.MCP.Components.Tools.RunnerTools do
  @moduledoc false

  alias Tuist.Environment
  alias Tuist.MCP.Formatter
  alias Tuist.MCP.Tool, as: MCPTool
  alias Tuist.Runners.Profile
  alias Tuist.Runners.Profiles
  alias Tuist.Runners.RemoteBuilds

  def authorize_account(arguments, assigns) do
    with {:ok, account} <- MCPTool.resolve_and_authorize_account(arguments, assigns, :read, :runners),
         true <- Environment.runners_available?() do
      {:ok, account}
    else
      false -> {:error, "Runners are not enabled for this account."}
      {:error, _message} = error -> error
    end
  end

  def authorize_runners_update(arguments, assigns) do
    with {:ok, account} <- MCPTool.resolve_and_authorize_account(arguments, assigns, :update, :runners),
         true <- Environment.runners_available?() do
      {:ok, account}
    else
      false -> {:error, "Runners are not enabled for this account."}
      {:error, _message} = error -> error
    end
  end

  def job_schema do
    %{
      "type" => "object",
      "properties" => %{
        "workflow_job_id" => %{"type" => "integer"},
        "repository" => %{"type" => "string"},
        "workflow_run_id" => %{"type" => "integer"},
        "workflow_name" => %{"type" => "string"},
        "run_attempt" => %{"type" => "integer"},
        "job_name" => %{"type" => "string"},
        "head_branch" => %{"type" => "string"},
        "head_sha" => %{"type" => "string"},
        "status" => %{"type" => "string"},
        "conclusion" => %{"type" => "string"},
        "platform" => %{"type" => "string"},
        "vcpus" => %{"type" => "integer"},
        "memory_gb" => %{"type" => "integer"},
        "requested_dispatch_label" => %{"type" => "string"},
        "enqueued_at" => %{"type" => "string"},
        "claimed_at" => %{"type" => ["string", "null"]},
        "started_at" => %{"type" => ["string", "null"]},
        "completed_at" => %{"type" => ["string", "null"]},
        "log_archived_at" => %{"type" => ["string", "null"]},
        "updated_at" => %{"type" => "string"}
      },
      "required" => [
        "workflow_job_id",
        "repository",
        "workflow_run_id",
        "workflow_name",
        "run_attempt",
        "job_name",
        "head_branch",
        "head_sha",
        "status",
        "conclusion",
        "platform",
        "vcpus",
        "memory_gb",
        "requested_dispatch_label",
        "enqueued_at",
        "claimed_at",
        "started_at",
        "completed_at",
        "log_archived_at",
        "updated_at"
      ],
      "additionalProperties" => false
    }
  end

  @doc """
  `job_schema/0` plus the fields only `get_runner_job` returns, because each
  takes its own query: `waiting_for_concurrency_limit` and `out_of_memory`.
  """
  def job_detail_schema do
    job_schema()
    |> put_in(["properties", "waiting_for_concurrency_limit"], %{
      "type" => "boolean",
      "description" => "Whether the job is queued because running it now would exceed the account's concurrency limit."
    })
    |> put_in(["properties", "out_of_memory"], %{
      "type" => ["object", "null"],
      "description" =>
        "What the runner VM killed for running out of memory during the job, or null when it killed nothing.",
      "properties" => %{
        "kill_count" => %{"type" => "integer", "description" => "Processes the runner VM killed."},
        "first_kill_at" => %{"type" => "string", "description" => "When the first kill was reported (ISO 8601)."},
        "victim" => %{
          "type" => ["object", "null"],
          "description" => "The process killed last, or null when the runner did not name it.",
          "properties" => %{
            "process" => %{"type" => "string"},
            "memory_bytes" => %{"type" => "integer", "description" => "Memory the process was using."},
            "container" => %{
              "type" => ["string", "null"],
              "description" => "Its Docker container: null outside a container, docker-build for a docker build step."
            },
            "image" => %{"type" => ["string", "null"], "description" => "That container's image."}
          },
          "required" => ["process", "memory_bytes", "container", "image"],
          "additionalProperties" => false
        },
        "description" => %{
          "type" => "string",
          "description" => "What happened and what to change, as the job page's \"Ran out of memory\" alert says it."
        }
      },
      "required" => ["kill_count", "first_kill_at", "victim", "description"],
      "additionalProperties" => false
    })
    |> Map.update!("required", &(&1 ++ ["waiting_for_concurrency_limit", "out_of_memory"]))
  end

  def workflow_schema do
    %{
      "type" => "object",
      "properties" => %{
        "workflow_name" => %{"type" => "string"},
        "repository" => %{"type" => "string"},
        "total_jobs" => %{"type" => "integer"},
        "success_count" => %{"type" => "integer"},
        "failure_count" => %{"type" => "integer"},
        "cancelled_count" => %{"type" => "integer"},
        "skipped_count" => %{"type" => "integer"},
        "in_progress_count" => %{"type" => "integer"},
        "avg_duration_ms" => %{"type" => ["number", "null"]},
        "last_run_at" => %{"type" => "string"}
      },
      "required" => [
        "workflow_name",
        "repository",
        "total_jobs",
        "success_count",
        "failure_count",
        "cancelled_count",
        "skipped_count",
        "in_progress_count",
        "avg_duration_ms",
        "last_run_at"
      ],
      "additionalProperties" => false
    }
  end

  def profile_schema do
    %{
      "type" => "object",
      "properties" => %{
        "id" => %{"type" => "integer"},
        "name" => %{"type" => "string"},
        "platform" => %{"type" => "string", "enum" => ["linux", "macos"]},
        "vcpus" => %{"type" => "integer"},
        "memory_gb" => %{"type" => "integer"},
        "xcode_version" => %{"type" => ["string", "null"]},
        "os_version" => %{
          "type" => ["string", "null"],
          "description" =>
            "The OS release of the profile: an Ubuntu release on Linux, for example ubuntu-24.04, or a macOS release on macOS, for example macos-27. Null on a macOS profile created before macOS releases were selectable, which runs on macos-26."
        },
        "protected" => %{"type" => "boolean"},
        "runs_on_label" => %{
          "type" => "string",
          "description" => "The label workflows reference in runs-on to run jobs on this profile."
        },
        "cache_writer_all_branches" => %{
          "type" => "boolean",
          "description" =>
            "Whether every successful job from the repository saves custom cache volume changes, including merge queue jobs without fork pull requests. When false, only the default branch and the additional branches save, and merge queue jobs save only when an additional branch names the queue, such as gh-readonly-queue/*."
        },
        "cache_writer_default_branch" => %{
          "type" => "boolean",
          "description" => "Whether jobs on each repository's default branch save custom cache volume changes."
        },
        "cache_writer_branches" => %{
          "type" => "array",
          "items" => %{"type" => "string"},
          "description" => "Additional branch names or * patterns whose jobs save custom cache volume changes."
        },
        "account_image_id" => %{
          "type" => ["string", "null"],
          "description" =>
            "The account image this Linux profile's jobs run instead of its Ubuntu release's Tuist runner image, or null."
        },
        "inserted_at" => %{"type" => "string"},
        "updated_at" => %{"type" => "string"}
      },
      "required" => [
        "id",
        "name",
        "platform",
        "vcpus",
        "memory_gb",
        "xcode_version",
        "os_version",
        "protected",
        "runs_on_label",
        "cache_writer_all_branches",
        "cache_writer_default_branch",
        "cache_writer_branches",
        "account_image_id",
        "inserted_at",
        "updated_at"
      ],
      "additionalProperties" => false
    }
  end

  def job_step_schema do
    %{
      "type" => "object",
      "properties" => %{
        "number" => %{"type" => "integer"},
        "name" => %{"type" => "string"},
        "status" => %{"type" => "string"},
        "conclusion" => %{"type" => "string"},
        "started_at" => %{"type" => ["string", "null"]},
        "completed_at" => %{"type" => ["string", "null"]}
      },
      "required" => ["number", "name", "status", "conclusion", "started_at", "completed_at"],
      "additionalProperties" => false
    }
  end

  def job_metric_schema do
    %{
      "type" => "object",
      "properties" => %{
        "timestamp" => %{"type" => "number"},
        "cpu_usage_percent" => %{"type" => "number"},
        "cpu_iowait_percent" => %{"type" => "number"},
        "memory_used_bytes" => %{"type" => "integer"},
        "memory_total_bytes" => %{"type" => "integer"},
        "network_bytes_in" => %{"type" => "integer"},
        "network_bytes_out" => %{"type" => "integer"},
        "disk_used_bytes" => %{"type" => "integer"},
        "disk_total_bytes" => %{"type" => "integer"},
        "oom_kill_count" => %{
          "type" => "integer",
          "description" => "Processes the runner VM killed for running out of memory since the job started."
        },
        "oom_victim_process" => %{
          "type" => "string",
          "description" => "The process the runner VM killed last for running out of memory, or empty."
        },
        "oom_victim_memory_bytes" => %{"type" => "integer", "description" => "Memory that process was using."},
        "oom_victim_container" => %{
          "type" => "string",
          "description" =>
            "That process's Docker container: empty outside a container, docker-build for a docker build step."
        },
        "oom_victim_image" => %{"type" => "string", "description" => "That container's image, or empty."}
      },
      "required" => [
        "timestamp",
        "cpu_usage_percent",
        "cpu_iowait_percent",
        "memory_used_bytes",
        "memory_total_bytes",
        "network_bytes_in",
        "network_bytes_out",
        "disk_used_bytes",
        "disk_total_bytes",
        "oom_kill_count",
        "oom_victim_process",
        "oom_victim_memory_bytes",
        "oom_victim_container",
        "oom_victim_image"
      ],
      "additionalProperties" => false
    }
  end

  def job_log_schema do
    %{
      "type" => "object",
      "properties" => %{
        "line_number" => %{"type" => "integer"},
        "ts" => %{"type" => ["string", "null"]},
        "message" => %{"type" => "string"}
      },
      "required" => ["line_number", "ts", "message"],
      "additionalProperties" => false
    }
  end

  def serialize_job(job) do
    %{
      workflow_job_id: job.workflow_job_id,
      repository: job.repository,
      workflow_run_id: job.workflow_run_id,
      workflow_name: job.workflow_name,
      run_attempt: job.run_attempt,
      job_name: job.job_name,
      head_branch: job.head_branch,
      head_sha: job.head_sha,
      status: job.status,
      conclusion: job.conclusion,
      platform: job.platform,
      vcpus: job.vcpus,
      memory_gb: job.memory_gb,
      requested_dispatch_label: job.requested_dispatch_label,
      enqueued_at: Formatter.iso8601(job.enqueued_at),
      claimed_at: Formatter.iso8601(job.claimed_at),
      started_at: Formatter.iso8601(job.started_at),
      completed_at: Formatter.iso8601(job.completed_at),
      log_archived_at: Formatter.iso8601(job.log_archived_at),
      updated_at: Formatter.iso8601(job.updated_at)
    }
  end

  def serialize_workflow(workflow) do
    %{
      workflow_name: workflow.workflow_name,
      repository: workflow.repository,
      total_jobs: workflow.total_jobs,
      success_count: workflow.success_count,
      failure_count: workflow.failure_count,
      cancelled_count: workflow.cancelled_count,
      skipped_count: workflow.skipped_count,
      in_progress_count: workflow.in_progress_count,
      avg_duration_ms: workflow.avg_duration_ms,
      last_run_at: Formatter.iso8601(workflow.last_run_at)
    }
  end

  def serialize_profile(profile) do
    %{
      id: profile.id,
      name: profile.name,
      platform: to_string(profile.platform),
      vcpus: profile.vcpus,
      memory_gb: profile.memory_gb,
      xcode_version: profile.xcode_version,
      os_version: profile.os_version,
      protected: profile.protected,
      runs_on_label: Profile.dispatch_label(profile),
      cache_writer_all_branches: profile.cache_writer_all_branches,
      cache_writer_default_branch: profile.cache_writer_default_branch,
      cache_writer_branches: profile.cache_writer_branches || [],
      account_image_id: profile.account_image_id,
      inserted_at: Formatter.iso8601(profile.inserted_at),
      updated_at: Formatter.iso8601(profile.updated_at)
    }
  end

  def profile_resource_properties do
    %{
      "vcpus" => %{"type" => "integer", "description" => "vCPUs of an available shape for the platform."},
      "memory_gb" => %{"type" => "integer", "description" => "Memory in GB of an available shape for the platform."},
      "xcode_version" => %{
        "type" => "string",
        "description" => "An available Xcode version, for example 26.5. Required for macOS profiles."
      },
      "os_version" => %{
        "type" => "string",
        "description" =>
          "An available OS release: an Ubuntu release for Linux profiles, for example ubuntu-24.04, or a macOS release for macOS profiles, for example macos-27, whose xcode_versions the Xcode version must be in. Defaults to the platform's catalog default."
      },
      "account_image_id" => %{
        "type" => ["string", "null"],
        "description" =>
          "Linux only: a converted account image (list_account_images) to run this profile's jobs on instead of the Ubuntu release, or null to go back. Each job starts on a fresh runner that pulls the image, so jobs start cold. Early access."
      }
    }
  end

  def cache_writer_properties do
    %{
      "cache_writer_all_branches" => %{
        "type" => "boolean",
        "description" =>
          "Whether every successful job from the repository saves, including merge queue jobs without fork pull requests. Defaults to true. When false, only the default branch and the additional branches save, and merge queue jobs save only when an additional branch names the queue, such as gh-readonly-queue/*."
      },
      "cache_writer_default_branch" => %{
        "type" => "boolean",
        "description" => "Whether jobs on each repository's default branch save. Defaults to true."
      },
      "cache_writer_branches" => %{
        "type" => "array",
        "items" => %{"type" => "string"},
        "description" => "Additional branch names or * patterns that save. An empty list removes them."
      }
    }
  end

  def catalog_schema do
    %{
      "type" => "object",
      "properties" => %{
        "shapes" => %{
          "type" => "array",
          "items" => %{
            "type" => "object",
            "properties" => %{
              "platform" => %{"type" => "string", "enum" => ["linux", "macos"]},
              "vcpus" => %{"type" => "integer"},
              "memory_gb" => %{"type" => "integer"},
              "default" => %{"type" => "boolean"}
            },
            "required" => ["platform", "vcpus", "memory_gb", "default"],
            "additionalProperties" => false
          }
        },
        "xcode_versions" => %{
          "type" => "array",
          "items" => %{
            "type" => "object",
            "properties" => %{
              "xcode_version" => %{"type" => "string"},
              "default" => %{"type" => "boolean"}
            },
            "required" => ["xcode_version", "default"],
            "additionalProperties" => false
          }
        },
        "os_versions" => %{
          "type" => "array",
          "items" => %{
            "type" => "object",
            "properties" => %{
              "os_version" => %{"type" => "string"},
              "label" => %{"type" => "string"},
              "default" => %{"type" => "boolean"}
            },
            "required" => ["os_version", "label", "default"],
            "additionalProperties" => false
          }
        },
        "macos_os_versions" => %{
          "type" => "array",
          "items" => %{
            "type" => "object",
            "properties" => %{
              "os_version" => %{"type" => "string"},
              "label" => %{"type" => "string"},
              "default" => %{"type" => "boolean"},
              "xcode_versions" => %{"type" => "array", "items" => %{"type" => "string"}}
            },
            "required" => ["os_version", "label", "default", "xcode_versions"],
            "additionalProperties" => false
          }
        }
      },
      "required" => ["shapes", "xcode_versions", "os_versions", "macos_os_versions"],
      "additionalProperties" => false
    }
  end

  def fetch_profile(account, name) do
    case Profiles.get_by_name(account, name) do
      %Profile{} = profile -> {:ok, profile}
      nil -> {:error, "The runner profile was not found."}
    end
  end

  def profile_result({:ok, profile}), do: {:ok, profile}
  def profile_result({:error, reason}), do: {:error, Profiles.error_message(reason)}

  def serialize_job_step(step) do
    %{
      number: step.number,
      name: step.name,
      status: step.status,
      conclusion: step.conclusion,
      started_at: Formatter.iso8601(step.started_at),
      completed_at: Formatter.iso8601(step.completed_at)
    }
  end

  def serialize_job_metric(metric), do: metric

  def serialize_job_log(line) do
    %{line_number: line.line_number, ts: Formatter.iso8601(line.ts), message: line.message}
  end

  # A public account's remote builds are its members' only
  # (`RemoteBuilds.job_readable?/3`); others get the error a missing job gets.
  def with_job(assigns, account, workflow_job_id, fun) do
    with true <- RemoteBuilds.job_readable?(MCPTool.authenticated_subject(assigns), account, workflow_job_id),
         {:ok, job} <- Tuist.Runners.Jobs.get_for_account(account.id, workflow_job_id) do
      fun.(job)
    else
      _ -> {:error, "Runner job not found: #{workflow_job_id}"}
    end
  end

  def jobs_options(arguments) do
    Enum.flat_map(
      [
        :status,
        :conclusion,
        :repository,
        :workflow_name,
        :job_name,
        :head_branch,
        :platform,
        :search,
        :sort_by,
        :sort_order
      ],
      fn key -> if value = Map.get(arguments, Atom.to_string(key)), do: [{key, value}], else: [] end
    )
  end

  def workflows_options(arguments) do
    Enum.flat_map([:repository, :workflow_name, :head_branch, :platform, :sort_by, :sort_order], fn key ->
      if value = Map.get(arguments, Atom.to_string(key)), do: [{key, value}], else: []
    end)
  end

  def pagination_metadata(page, page_size, total_count) do
    total_pages = ceil(total_count / page_size)

    %{
      has_next_page: page < total_pages,
      has_previous_page: page > 1,
      total_count: total_count,
      total_pages: total_pages,
      current_page: page,
      page_size: page_size
    }
  end
end

defmodule Tuist.MCP.Components.Tools.ListRunnerJobs do
  @moduledoc """
  List CI runner jobs for an account.
  """

  use Tuist.MCP.Tool,
    name: "list_runner_jobs",
    title: "List Runner Jobs",
    read_only_hint: true,
    schema: %{
      "type" => "object",
      "properties" => %{
        "account_handle" => %{"type" => "string", "description" => "The account handle."},
        "page" => %{"type" => "integer", "description" => "Page number (default: 1)."},
        "page_size" => %{"type" => "integer", "description" => "Results per page (default: 20, maximum: 100)."},
        "status" => %{"type" => "string", "enum" => ["queued", "claimed", "running", "completed"]},
        "conclusion" => %{"type" => "string", "enum" => ["success", "failure", "cancelled", "skipped"]},
        "repository" => %{"type" => "string"},
        "workflow_name" => %{"type" => "string"},
        "job_name" => %{"type" => "string"},
        "head_branch" => %{"type" => "string"},
        "platform" => %{"type" => "string", "enum" => ["linux", "macos"]},
        "search" => %{"type" => "string"},
        "sort_by" => %{"type" => "string", "enum" => ["enqueued", "job", "workflow", "duration"]},
        "sort_order" => %{"type" => "string", "enum" => ["asc", "desc"]}
      },
      "required" => ["account_handle"],
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "jobs" => %{"type" => "array", "items" => Tuist.MCP.Components.Tools.RunnerTools.job_schema()},
        "pagination_metadata" => Tuist.MCP.Tool.pagination_metadata_schema()
      },
      "required" => ["jobs", "pagination_metadata"],
      "additionalProperties" => false
    }

  alias Tuist.MCP.Components.Tools.RunnerTools
  alias Tuist.MCP.Tool, as: MCPTool
  alias Tuist.Runners.Jobs

  @impl EMCP.Tool
  def description,
    do:
      "Find CI jobs by repository, workflow, branch or status. Compare enqueue, claim, start and completion times to separate waiting from execution."

  @impl EMCP.Tool
  def call(conn, arguments) do
    with :ok <- MCPTool.validate_input(__MODULE__, arguments),
         {:ok, account} <- RunnerTools.authorize_account(arguments, conn.assigns) do
      page = MCPTool.page(arguments)
      page_size = MCPTool.page_size(arguments)
      base_options = RunnerTools.jobs_options(arguments)
      total_count = Jobs.count_for_account(account.id, base_options)

      jobs =
        Jobs.list_for_account(
          account.id,
          base_options ++ [limit: page_size, offset: (page - 1) * page_size]
        )

      MCPTool.json_response(
        %{
          jobs: Enum.map(jobs, &RunnerTools.serialize_job/1),
          pagination_metadata: RunnerTools.pagination_metadata(page, page_size, total_count)
        },
        __MODULE__
      )
    else
      {:error, message} -> EMCP.Tool.error(message)
    end
  end
end

defmodule Tuist.MCP.Components.Tools.GetRunnerJob do
  @moduledoc """
  Get a CI runner job for an account.
  """

  use Tuist.MCP.Tool,
    name: "get_runner_job",
    title: "Get Runner Job",
    read_only_hint: true,
    schema: %{
      "type" => "object",
      "properties" => %{
        "account_handle" => %{"type" => "string", "description" => "The account handle."},
        "workflow_job_id" => %{"type" => "integer", "description" => "The workflow job identifier."}
      },
      "required" => ["account_handle", "workflow_job_id"],
      "additionalProperties" => false
    },
    output_schema: Tuist.MCP.Components.Tools.RunnerTools.job_detail_schema()

  alias Tuist.MCP.Components.Tools.RunnerTools
  alias Tuist.MCP.Tool, as: MCPTool
  alias Tuist.Runners.Concurrency
  alias Tuist.Runners.JobMetrics

  @impl EMCP.Tool
  def description,
    do:
      "Get one CI job's enqueue, claim, start and completion times, machine size and outcome, including out-of-memory diagnostics and suggested fixes."

  @impl EMCP.Tool
  def call(conn, %{"workflow_job_id" => workflow_job_id} = arguments) do
    with :ok <- MCPTool.validate_input(__MODULE__, arguments),
         {:ok, account} <- RunnerTools.authorize_account(arguments, conn.assigns),
         {:ok, job} <- RunnerTools.with_job(conn.assigns, account, workflow_job_id, &{:ok, &1}) do
      job
      |> RunnerTools.serialize_job()
      |> Map.put(:waiting_for_concurrency_limit, Concurrency.holding_back?(job))
      |> Map.put(:out_of_memory, JobMetrics.out_of_memory_report(job.workflow_job_id))
      |> MCPTool.json_response(__MODULE__)
    else
      {:error, message} -> EMCP.Tool.error(message)
    end
  end

  def call(_conn, _arguments), do: EMCP.Tool.error("Provide account_handle and workflow_job_id.")
end

defmodule Tuist.MCP.Components.Tools.ListRunnerWorkflows do
  @moduledoc """
  List CI runner workflows for an account.
  """

  use Tuist.MCP.Tool,
    name: "list_runner_workflows",
    title: "List Runner Workflows",
    read_only_hint: true,
    schema: %{
      "type" => "object",
      "properties" => %{
        "account_handle" => %{"type" => "string", "description" => "The account handle."},
        "page" => %{"type" => "integer", "description" => "Page number (default: 1)."},
        "page_size" => %{"type" => "integer", "description" => "Results per page (default: 20, maximum: 100)."},
        "repository" => %{"type" => "string"},
        "workflow_name" => %{"type" => "string"},
        "head_branch" => %{"type" => "string"},
        "platform" => %{"type" => "string", "enum" => ["linux", "macos"]},
        "sort_by" => %{"type" => "string", "enum" => ["workflow", "success_rate", "jobs", "avg_duration"]},
        "sort_order" => %{"type" => "string", "enum" => ["asc", "desc"]}
      },
      "required" => ["account_handle"],
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "workflows" => %{"type" => "array", "items" => Tuist.MCP.Components.Tools.RunnerTools.workflow_schema()},
        "pagination_metadata" => Tuist.MCP.Tool.pagination_metadata_schema()
      },
      "required" => ["workflows", "pagination_metadata"],
      "additionalProperties" => false
    }

  alias Tuist.MCP.Components.Tools.RunnerTools
  alias Tuist.MCP.Tool, as: MCPTool
  alias Tuist.Runners.Jobs

  @impl EMCP.Tool
  def description, do: "Compare CI workflows by repository, job outcome counts, average duration and last run."

  @impl EMCP.Tool
  def call(conn, arguments) do
    with :ok <- MCPTool.validate_input(__MODULE__, arguments),
         {:ok, account} <- RunnerTools.authorize_account(arguments, conn.assigns) do
      page = MCPTool.page(arguments)
      page_size = MCPTool.page_size(arguments)
      base_options = RunnerTools.workflows_options(arguments)
      total_count = Jobs.count_workflows_for_account(account.id, base_options)

      workflows =
        Jobs.list_workflows_for_account(
          account.id,
          base_options ++ [limit: page_size, offset: (page - 1) * page_size]
        )

      MCPTool.json_response(
        %{
          workflows: Enum.map(workflows, &RunnerTools.serialize_workflow/1),
          pagination_metadata: RunnerTools.pagination_metadata(page, page_size, total_count)
        },
        __MODULE__
      )
    else
      {:error, message} -> EMCP.Tool.error(message)
    end
  end
end

defmodule Tuist.MCP.Components.Tools.ListRunnerProfiles do
  @moduledoc """
  List CI runner profiles for an account.
  """

  use Tuist.MCP.Tool,
    name: "list_runner_profiles",
    title: "List Runner Profiles",
    read_only_hint: true,
    schema: %{
      "type" => "object",
      "properties" => %{
        "account_handle" => %{"type" => "string", "description" => "The account handle."}
      },
      "required" => ["account_handle"],
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "profiles" => %{"type" => "array", "items" => Tuist.MCP.Components.Tools.RunnerTools.profile_schema()}
      },
      "required" => ["profiles"],
      "additionalProperties" => false
    }

  alias Tuist.MCP.Components.Tools.RunnerTools
  alias Tuist.MCP.Tool, as: MCPTool
  alias Tuist.Runners.Profiles

  @impl EMCP.Tool
  def description,
    do: "List configured runner profiles with runs-on labels, CPU, memory, OS, Xcode version and cache write policy."

  @impl EMCP.Tool
  def call(conn, arguments) do
    with :ok <- MCPTool.validate_input(__MODULE__, arguments),
         {:ok, account} <- RunnerTools.authorize_account(arguments, conn.assigns) do
      profiles = account |> Profiles.list_for_account() |> Enum.map(&RunnerTools.serialize_profile/1)
      MCPTool.json_response(%{profiles: profiles}, __MODULE__)
    else
      {:error, message} -> EMCP.Tool.error(message)
    end
  end
end

defmodule Tuist.MCP.Components.Tools.GetRunnerCatalog do
  @moduledoc """
  List the machine shapes and Xcode versions runner profiles can use.
  """

  use Tuist.MCP.Tool,
    name: "get_runner_catalog",
    title: "Get Runner Catalog",
    read_only_hint: true,
    schema: %{
      "type" => "object",
      "properties" => %{
        "account_handle" => %{"type" => "string", "description" => "The account handle."}
      },
      "required" => ["account_handle"],
      "additionalProperties" => false
    },
    output_schema: Tuist.MCP.Components.Tools.RunnerTools.catalog_schema()

  alias Tuist.MCP.Components.Tools.RunnerTools
  alias Tuist.MCP.Tool, as: MCPTool
  alias Tuist.Runners.Profiles

  @impl EMCP.Tool
  def description,
    do:
      "List the machine shapes (vcpus and memory_gb per platform) and macOS Xcode versions a runner profile can use. Entries marked default are what the default profiles use."

  @impl EMCP.Tool
  def call(conn, arguments) do
    with :ok <- MCPTool.validate_input(__MODULE__, arguments),
         {:ok, _account} <- RunnerTools.authorize_account(arguments, conn.assigns) do
      MCPTool.json_response(Profiles.catalog(), __MODULE__)
    else
      {:error, message} -> EMCP.Tool.error(message)
    end
  end
end

defmodule Tuist.MCP.Components.Tools.CreateRunnerProfile do
  @moduledoc """
  Create a CI runner profile.
  """

  use Tuist.MCP.Tool,
    name: "create_runner_profile",
    title: "Create Runner Profile",
    read_only_hint: false,
    schema: %{
      "type" => "object",
      "properties" =>
        Map.merge(
          %{
            "account_handle" => %{"type" => "string", "description" => "The account handle."},
            "name" => %{
              "type" => "string",
              "description" =>
                "The profile name: up to 32 lowercase letters, digits, and hyphens, starting with a letter. runner, runners, and tuist are reserved. Workflows reference it as runs_on_label."
            },
            "platform" => %{"type" => "string", "enum" => ["linux", "macos"]}
          },
          Map.merge(
            Tuist.MCP.Components.Tools.RunnerTools.profile_resource_properties(),
            Tuist.MCP.Components.Tools.RunnerTools.cache_writer_properties()
          )
        ),
      "required" => ["account_handle", "name", "platform", "vcpus", "memory_gb"],
      "additionalProperties" => false
    },
    output_schema: Tuist.MCP.Components.Tools.RunnerTools.profile_schema()

  alias Tuist.MCP.Components.Tools.RunnerTools
  alias Tuist.MCP.Tool, as: MCPTool
  alias Tuist.Runners.Profiles

  @impl EMCP.Tool
  def description,
    do:
      "Create a runner profile that pins a platform, a machine shape and, on macOS, an Xcode version, or on Linux an Ubuntu release. Use get_runner_catalog for the available shapes, Xcode versions and Ubuntu releases. Reference the returned runs_on_label in a workflow's runs-on. Requires account administration or the account:runners:write scope."

  @impl EMCP.Tool
  def call(conn, arguments) do
    attrs =
      Map.take(arguments, [
        "name",
        "platform",
        "vcpus",
        "memory_gb",
        "xcode_version",
        "os_version",
        "account_image_id",
        "cache_writer_all_branches",
        "cache_writer_default_branch",
        "cache_writer_branches"
      ])

    with :ok <- MCPTool.validate_input(__MODULE__, arguments),
         {:ok, account} <- RunnerTools.authorize_runners_update(arguments, conn.assigns),
         {:ok, profile} <- RunnerTools.profile_result(Profiles.create(account, attrs)) do
      MCPTool.json_response(RunnerTools.serialize_profile(profile), __MODULE__)
    else
      {:error, message} -> EMCP.Tool.error(message)
    end
  end
end

defmodule Tuist.MCP.Components.Tools.UpdateRunnerProfile do
  @moduledoc """
  Update a CI runner profile.
  """

  use Tuist.MCP.Tool,
    name: "update_runner_profile",
    title: "Update Runner Profile",
    read_only_hint: false,
    destructive_hint: true,
    schema: %{
      "type" => "object",
      "properties" =>
        Map.merge(
          %{
            "account_handle" => %{"type" => "string", "description" => "The account handle."},
            "profile_name" => %{
              "type" => "string",
              "description" => "The profile name, without the runs-on label prefix."
            }
          },
          Map.merge(
            Tuist.MCP.Components.Tools.RunnerTools.profile_resource_properties(),
            Tuist.MCP.Components.Tools.RunnerTools.cache_writer_properties()
          )
        ),
      "required" => ["account_handle", "profile_name"],
      "additionalProperties" => false
    },
    output_schema: Tuist.MCP.Components.Tools.RunnerTools.profile_schema()

  alias Tuist.MCP.Components.Tools.RunnerTools
  alias Tuist.MCP.Tool, as: MCPTool
  alias Tuist.Runners.Profiles

  @impl EMCP.Tool
  def description,
    do:
      ~s(Update a runner profile's machine shape, Xcode version, Ubuntu release, or which jobs save custom cache volume changes. Omitted fields keep their value; the name and platform can't change. Pass vcpus and memory_gb together, picking a shape from get_runner_catalog. By default every successful job from the repository saves; fork pull requests, merge queue jobs that build one, pull_request_target jobs and GitLab merge requests from forks never do. Set cache_writer_all_branches to false to save only from the default branch, unless cache_writer_default_branch is false, and from cache_writer_branches, which replaces the additional branch names or * patterns that save, for example ["release/*"]; merge queue jobs then save only when a pattern names the queue, such as gh-readonly-queue/*. Narrowing the policy discards pending saves it no longer allows. Requires account administration or the account:runners:write scope.)

  @impl EMCP.Tool
  def call(conn, arguments) do
    attrs =
      Map.take(arguments, [
        "vcpus",
        "memory_gb",
        "xcode_version",
        "os_version",
        "account_image_id",
        "cache_writer_all_branches",
        "cache_writer_default_branch",
        "cache_writer_branches"
      ])

    with :ok <- MCPTool.validate_input(__MODULE__, arguments),
         {:ok, account} <- RunnerTools.authorize_runners_update(arguments, conn.assigns),
         {:ok, profile} <- RunnerTools.fetch_profile(account, arguments["profile_name"]),
         {:ok, profile} <- RunnerTools.profile_result(Profiles.update(profile, attrs)) do
      MCPTool.json_response(RunnerTools.serialize_profile(profile), __MODULE__)
    else
      {:error, message} -> EMCP.Tool.error(message)
    end
  end
end

defmodule Tuist.MCP.Components.Tools.DeleteRunnerProfile do
  @moduledoc """
  Delete a CI runner profile.
  """

  use Tuist.MCP.Tool,
    name: "delete_runner_profile",
    title: "Delete Runner Profile",
    read_only_hint: false,
    destructive_hint: true,
    schema: %{
      "type" => "object",
      "properties" => %{
        "account_handle" => %{"type" => "string", "description" => "The account handle."},
        "profile_name" => %{
          "type" => "string",
          "description" => "The profile name, without the runs-on label prefix."
        }
      },
      "required" => ["account_handle", "profile_name"],
      "additionalProperties" => false
    },
    output_schema: Tuist.MCP.Components.Tools.RunnerTools.profile_schema()

  alias Tuist.MCP.Components.Tools.RunnerTools
  alias Tuist.MCP.Tool, as: MCPTool
  alias Tuist.Runners.Profiles

  @impl EMCP.Tool
  def description,
    do:
      "Delete a runner profile after user confirmation. Jobs that request its runs-on label stop being picked up; running jobs finish. Default profiles can't be deleted. Requires account administration or the account:runners:write scope."

  @impl EMCP.Tool
  def call(conn, arguments) do
    with :ok <- MCPTool.validate_input(__MODULE__, arguments),
         {:ok, account} <- RunnerTools.authorize_runners_update(arguments, conn.assigns),
         {:ok, profile} <- RunnerTools.fetch_profile(account, arguments["profile_name"]),
         {:ok, profile} <- RunnerTools.profile_result(Profiles.delete(profile)) do
      MCPTool.json_response(RunnerTools.serialize_profile(profile), __MODULE__)
    else
      {:error, message} -> EMCP.Tool.error(message)
    end
  end
end

defmodule Tuist.MCP.Components.Tools.ListRunnerJobSteps do
  @moduledoc """
  List the steps recorded for a CI runner job.
  """

  use Tuist.MCP.Tool,
    name: "list_runner_job_steps",
    title: "List Runner Job Steps",
    read_only_hint: true,
    schema: %{
      "type" => "object",
      "properties" => %{
        "account_handle" => %{"type" => "string", "description" => "The account handle."},
        "workflow_job_id" => %{"type" => "integer", "description" => "The workflow job identifier."}
      },
      "required" => ["account_handle", "workflow_job_id"],
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "steps" => %{"type" => "array", "items" => Tuist.MCP.Components.Tools.RunnerTools.job_step_schema()}
      },
      "required" => ["steps"],
      "additionalProperties" => false
    }

  alias Tuist.MCP.Components.Tools.RunnerTools
  alias Tuist.MCP.Tool, as: MCPTool
  alias Tuist.Runners.JobSteps

  @impl EMCP.Tool
  def description, do: "Find slow or failed steps in one CI job by name, start and completion times and conclusion."

  @impl EMCP.Tool
  def call(conn, %{"workflow_job_id" => workflow_job_id} = arguments) do
    with :ok <- MCPTool.validate_input(__MODULE__, arguments),
         {:ok, account} <- RunnerTools.authorize_account(arguments, conn.assigns),
         {:ok, response} <-
           RunnerTools.with_job(conn.assigns, account, workflow_job_id, fn job ->
             {:ok, %{steps: Enum.map(JobSteps.list_for_job(job.workflow_job_id), &RunnerTools.serialize_job_step/1)}}
           end) do
      MCPTool.json_response(response, __MODULE__)
    else
      {:error, message} -> EMCP.Tool.error(message)
    end
  end

  def call(_conn, _arguments), do: EMCP.Tool.error("Provide account_handle and workflow_job_id.")
end

defmodule Tuist.MCP.Components.Tools.ListRunnerJobMetrics do
  @moduledoc """
  List machine metrics recorded for a CI runner job.
  """

  use Tuist.MCP.Tool,
    name: "list_runner_job_metrics",
    title: "List Runner Job Metrics",
    read_only_hint: true,
    schema: %{
      "type" => "object",
      "properties" => %{
        "account_handle" => %{"type" => "string", "description" => "The account handle."},
        "workflow_job_id" => %{"type" => "integer", "description" => "The workflow job identifier."}
      },
      "required" => ["account_handle", "workflow_job_id"],
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "metrics" => %{"type" => "array", "items" => Tuist.MCP.Components.Tools.RunnerTools.job_metric_schema()}
      },
      "required" => ["metrics"],
      "additionalProperties" => false
    }

  alias Tuist.MCP.Components.Tools.RunnerTools
  alias Tuist.MCP.Tool, as: MCPTool
  alias Tuist.Runners.JobMetrics

  @impl EMCP.Tool
  def description,
    do:
      "Inspect CPU, memory, disk and network samples during a CI job, including recorded out-of-memory kills and victim processes."

  @impl EMCP.Tool
  def call(conn, %{"workflow_job_id" => workflow_job_id} = arguments) do
    with :ok <- MCPTool.validate_input(__MODULE__, arguments),
         {:ok, account} <- RunnerTools.authorize_account(arguments, conn.assigns),
         {:ok, response} <-
           RunnerTools.with_job(conn.assigns, account, workflow_job_id, fn job ->
             {:ok,
              %{metrics: Enum.map(JobMetrics.list_for_job(job.workflow_job_id), &RunnerTools.serialize_job_metric/1)}}
           end) do
      MCPTool.json_response(response, __MODULE__)
    else
      {:error, message} -> EMCP.Tool.error(message)
    end
  end

  def call(_conn, _arguments), do: EMCP.Tool.error("Provide account_handle and workflow_job_id.")
end

defmodule Tuist.MCP.Components.Tools.ListRunnerJobLogs do
  @moduledoc """
  List captured log lines for a CI runner job.
  """

  use Tuist.MCP.Tool,
    name: "list_runner_job_logs",
    title: "List Runner Job Logs",
    read_only_hint: true,
    schema: %{
      "type" => "object",
      "properties" => %{
        "account_handle" => %{"type" => "string", "description" => "The account handle."},
        "workflow_job_id" => %{"type" => "integer", "description" => "The workflow job identifier."},
        "offset" => %{"type" => "integer", "description" => "Zero-based log-line offset."},
        "limit" => %{"type" => "integer", "description" => "Maximum number of lines, up to 500."}
      },
      "required" => ["account_handle", "workflow_job_id"],
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "lines" => %{"type" => "array", "items" => Tuist.MCP.Components.Tools.RunnerTools.job_log_schema()}
      },
      "required" => ["lines"],
      "additionalProperties" => false
    }

  alias Tuist.MCP.Components.Tools.RunnerTools
  alias Tuist.MCP.Tool, as: MCPTool
  alias Tuist.Runners.JobLogs

  @impl EMCP.Tool
  def description, do: "Read captured CI job output by line offset, up to 500 lines per call."

  @impl EMCP.Tool
  def call(conn, %{"workflow_job_id" => workflow_job_id} = arguments) do
    with :ok <- MCPTool.validate_input(__MODULE__, arguments),
         {:ok, account} <- RunnerTools.authorize_account(arguments, conn.assigns),
         {:ok, response} <-
           RunnerTools.with_job(conn.assigns, account, workflow_job_id, fn job ->
             limit = arguments |> Map.get("limit", 200) |> max(1) |> min(500)
             offset = arguments |> Map.get("offset", 0) |> max(0)

             {:ok,
              %{
                lines:
                  job.workflow_job_id
                  |> JobLogs.list_for_job(limit: limit, offset: offset)
                  |> Enum.map(&RunnerTools.serialize_job_log/1)
              }}
           end) do
      MCPTool.json_response(response, __MODULE__)
    else
      {:error, message} -> EMCP.Tool.error(message)
    end
  end

  def call(_conn, _arguments), do: EMCP.Tool.error("Provide account_handle and workflow_job_id.")
end

defmodule Tuist.MCP.Components.Tools.StartRemoteBuild do
  @moduledoc """
  Queue a remote Xcode or Gradle build of a pushed commit on the account's runners.
  """

  use Tuist.MCP.Tool,
    name: "start_remote_build",
    title: "Start Remote Build",
    read_only_hint: false,
    destructive_hint: false,
    authorize: [action: :remote_build, category: :project],
    schema: %{
      "type" => "object",
      "properties" => %{
        "account_handle" => %{"type" => "string", "description" => "The account that owns the project."},
        "project_handle" => %{"type" => "string", "description" => "The project handle."},
        "action" => %{
          "type" => "string",
          "enum" => ["build", "test", "gradle"],
          "description" =>
            "build or test runs tuist xcodebuild on a macOS runner; gradle runs the Gradle wrapper on a Linux runner."
        },
        "commit_sha" => %{
          "type" => "string",
          "pattern" => "^[0-9a-f]{40}$",
          "description" =>
            "The full SHA of a commit pushed to the project's connected GitHub repository. Uncommitted or unpushed changes are not built."
        },
        "ref" => %{
          "type" => "string",
          "description" => "The ref the commit belongs to, such as refs/heads/main. Shown on the job."
        },
        "scheme" => %{"type" => "string", "description" => "Xcode only, and required for it. The scheme."},
        "configuration" => %{"type" => "string", "description" => "Xcode only. Defaults to Debug."},
        "destination" => %{
          "type" => "string",
          "description" =>
            "Xcode only. An xcodebuild destination. Builds default to generic/platform=iOS Simulator; tests to the newest iOS runtime's first iPhone."
        },
        "workspace" => %{
          "type" => "string",
          "description" => "Xcode only. The .xcworkspace, relative to the repository root."
        },
        "project_path" => %{
          "type" => "string",
          "description" => "Xcode only. The .xcodeproj, relative to the repository root."
        },
        "only_testing" => %{
          "type" => "array",
          "items" => %{"type" => "string"},
          "description" => "Xcode test only. Test identifiers, as xcodebuild's -only-testing takes them."
        },
        "arguments" => %{
          "type" => "array",
          "items" => %{"type" => "string"},
          "minItems" => 1,
          "maxItems" => 100,
          "description" =>
            "Gradle only, and required for it. The tasks and options passed to the Gradle wrapper, such as :app:assembleDebug."
        },
        "directory" => %{
          "type" => "string",
          "description" =>
            "Gradle only. The directory with the Gradle wrapper, relative to the repository root. Defaults to the root."
        },
        "preview" => %{
          "type" => "boolean",
          "description" => "false skips sharing the built app as a Preview. Defaults to true."
        },
        "idempotency_key" => %{
          "type" => "string",
          "description" => "Retrying with the same key returns the build queued first instead of a new one."
        }
      },
      "required" => ["account_handle", "project_handle", "action", "commit_sha"],
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "job" => Tuist.MCP.Components.Tools.RunnerTools.job_schema(),
        "job_url" => %{"type" => "string", "description" => "The job's dashboard page."},
        "created" => %{
          "type" => "boolean",
          "description" => "false when the idempotency key returned a build queued earlier."
        }
      },
      "required" => ["job", "job_url", "created"],
      "additionalProperties" => false
    }

  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.User
  alias Tuist.Docs
  alias Tuist.Environment
  alias Tuist.MCP.Components.Tools.RunnerTools
  alias Tuist.Repo
  alias Tuist.Runners.Jobs
  alias Tuist.Runners.RemoteBuilds

  @fields ~w(action commit_sha ref scheme configuration destination workspace project_path only_testing arguments directory preview idempotency_key)

  @impl EMCP.Tool
  def description,
    do:
      "Build or test a project at a pushed commit on the account's runners, as `tuist xcodebuild --remote` and `tuist gradle --remote` do. " <>
        "The job checks out the commit from the project's connected GitHub repository, runs the repository's tuist.toml [remote.macos] or [remote.linux] setup, " <>
        "and shares a built app as a private Preview. Follow it with get_runner_job and list_runner_job_logs. " <>
        "Requires account administration or the account:remote_builds:write scope; it uses the account's runner minutes. " <>
        "The build receives the account's build secrets only when the caller is an administrator or an account:runners:write token with access to all projects."

  def execute(conn, arguments, project) do
    attrs =
      arguments
      |> Map.take(@fields)
      |> Map.new(fn {key, value} -> {String.to_existing_atom(key), value} end)
      |> Map.merge(%{
        # No CLI queued it, so the newest release shares a Gradle build's APK.
        cli_version: if(arguments["action"] == "gradle", do: Docs.CLI.latest_release()),
        created_by_user_id: user_id(conn.assigns),
        created_by_token_id: token_id(conn.assigns),
        created_by_connection: AuthenticatedAccount.connection_identity(conn.assigns[:current_subject])
      })

    project = Repo.preload(project, :account)

    attrs =
      Map.put(
        attrs,
        :receives_secrets,
        Tuist.MCP.Authorization.authorize_request(conn.assigns, :remote_build_secrets, project.account, :runners)
      )

    with true <- Environment.runners_available?(),
         {:ok, job, outcome} <- RemoteBuilds.create(project, attrs),
         {:ok, runner_job} <- Jobs.get_for_account(project.account.id, job.workflow_job_id) do
      {:ok,
       %{
         job: RunnerTools.serialize_job(runner_job),
         job_url:
           "#{Environment.app_url()}/#{project.account.name}/runners/runs/#{runner_job.workflow_run_id}/jobs/#{runner_job.workflow_job_id}",
         created: outcome == :created
       }}
    else
      false -> {:error, "Runners are not enabled for this account."}
      {:error, %Ecto.Changeset{} = changeset} -> {:error, inspect(changeset.errors)}
      {:error, :not_found} -> {:error, "The queued job could not be read back."}
      {:error, reason} -> {:error, RemoteBuilds.error_message(reason)}
    end
  end

  defp user_id(%{current_user: %User{id: id}}), do: id
  defp user_id(%{current_subject: %AuthenticatedAccount{issued_by: %User{id: id}}}), do: id
  defp user_id(_assigns), do: nil

  defp token_id(%{current_subject: %AuthenticatedAccount{token_id: id}}), do: id
  defp token_id(_assigns), do: nil
end
