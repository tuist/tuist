defmodule Tuist.MCP.Components.Tools.SnapshotTools do
  @moduledoc """
  Shared serialization for the snapshot tools. A commit pools its builds
  (sets, shards, reruns) as the dashboard does.
  """

  alias Tuist.FeatureFlags
  alias Tuist.MCP.Formatter
  alias Tuist.Repo
  alias Tuist.Snapshots
  alias Tuist.Storage

  @url_expires_in 3600

  def url_expires_in, do: @url_expires_in

  def project_properties do
    %{
      "account_handle" => %{"type" => "string", "description" => "The account handle (organization or user)."},
      "project_handle" => %{"type" => "string", "description" => "The project handle."}
    }
  end

  def require_snapshots(project) do
    project = Repo.preload(project, :account)

    if FeatureFlags.snapshots_enabled?(project.account),
      do: {:ok, project},
      else: {:error, "Snapshots are not enabled for this account."}
  end

  @commit_properties %{
    "git_commit_sha" => %{"type" => "string"},
    "git_branch" => %{"type" => ["string", "null"]},
    "pull_request_number" => %{"type" => ["integer", "null"]},
    "status" => %{
      "type" => "string",
      "description" =>
        "The pull request verdict (needs_review, approved, rejected, passed), or baseline for a default-branch commit, whose counts say what it changed since the previous one."
    },
    "set_names" => %{"type" => "array", "items" => %{"type" => "string"}},
    "changed_count" => %{"type" => "integer"},
    "removed_count" => %{"type" => "integer"},
    "added_count" => %{"type" => "integer"},
    "unchanged_count" => %{"type" => "integer"},
    "baseline_commit_sha" => %{
      "type" => ["string", "null"],
      "description" => "The commit the counts compare with; null when there were no earlier snapshots."
    },
    "last_uploaded_at" => %{"type" => ["string", "null"]},
    "url" => %{"type" => "string"}
  }

  def commit_schema,
    do: %{
      "type" => "object",
      "properties" => @commit_properties,
      "required" => Map.keys(@commit_properties),
      "additionalProperties" => false
    }

  def serialize_commit(project, commit) do
    %{
      git_commit_sha: commit.git_commit_sha,
      git_branch: commit.git_branch,
      pull_request_number: commit.pull_request_number,
      status: commit.status,
      set_names: commit.set_names,
      changed_count: commit.changed_count,
      removed_count: commit.removed_count,
      added_count: commit.added_count,
      unchanged_count: commit.unchanged_count,
      baseline_commit_sha: commit.baseline_commit_sha,
      last_uploaded_at: commit.last_uploaded_at && Formatter.iso8601(commit.last_uploaded_at),
      url: Snapshots.commit_url(project, commit.git_commit_sha)
    }
  end

  def image_schema do
    %{
      "type" => "object",
      "properties" => %{
        "name" => %{"type" => "string"},
        "set_name" => %{"type" => ["string", "null"]},
        "display_name" => %{"type" => ["string", "null"]},
        "status" => %{"type" => ["string", "null"]},
        "diff_ratio" => %{"type" => ["number", "null"]},
        "head_url" => %{"type" => ["string", "null"]},
        "baseline_url" => %{"type" => ["string", "null"]},
        "diff_url" => %{"type" => ["string", "null"]}
      },
      "required" => ["name", "status"],
      "additionalProperties" => false
    }
  end

  def serialize_image(project, image) do
    %{
      name: image.name,
      set_name: image.set_name,
      display_name: image.display_name,
      status: image.status,
      diff_ratio: image.diff_ratio,
      head_url: blob_url(project, image.content_hash),
      baseline_url: blob_url(project, image.baseline_content_hash),
      diff_url:
        image.diff_key && Storage.generate_download_url(image.diff_key, project.account, expires_in: @url_expires_in)
    }
  end

  defp blob_url(_project, nil), do: nil

  defp blob_url(project, hash),
    do: Storage.generate_download_url(Snapshots.blob_key(project, hash), project.account, expires_in: @url_expires_in)
end

defmodule Tuist.MCP.Components.Tools.ListSnapshotCommits do
  @moduledoc "List a project's commits with snapshots, newest first."

  use Tuist.MCP.Tool,
    name: "list_snapshot_commits",
    title: "List Snapshot Commits",
    read_only_hint: true,
    authorize: [action: :read, category: :test],
    schema: %{
      "type" => "object",
      "properties" =>
        Map.merge(Tuist.MCP.Components.Tools.SnapshotTools.project_properties(), %{
          "git_branch" => %{"type" => "string", "description" => "Only this branch's commits."},
          "limit" => %{"type" => "integer", "description" => "At most this many commits (default 20, max 100)."}
        }),
      "required" => ["account_handle", "project_handle"],
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "commits" => %{"type" => "array", "items" => Tuist.MCP.Components.Tools.SnapshotTools.commit_schema()}
      },
      "required" => ["commits"],
      "additionalProperties" => false
    }

  alias Tuist.MCP.Components.Tools.SnapshotTools
  alias Tuist.Snapshots

  @impl EMCP.Tool
  def description,
    do:
      "List a project's commits with snapshot builds, newest first, with each commit's verdict and counts. A default-branch commit's counts compare it with the previous default-branch commit that has snapshots. Read the changed images with get_snapshot_commit."

  def execute(_conn, args, project) do
    with {:ok, project} <- SnapshotTools.require_snapshots(project) do
      commits =
        Snapshots.list_commits(project,
          git_branch: args["git_branch"],
          limit: args["limit"] || 20
        )

      {:ok, %{commits: Enum.map(commits, &SnapshotTools.serialize_commit(project, &1))}}
    end
  end
end

defmodule Tuist.MCP.Components.Tools.GetSnapshotCommit do
  @moduledoc "A commit's snapshots: its verdict and the images that changed, with image URLs."

  use Tuist.MCP.Tool,
    name: "get_snapshot_commit",
    title: "Get Snapshot Commit",
    read_only_hint: true,
    authorize: [action: :read, category: :test],
    schema: %{
      "type" => "object",
      "properties" =>
        Map.merge(Tuist.MCP.Components.Tools.SnapshotTools.project_properties(), %{
          "git_commit_sha" => %{"type" => "string", "description" => "The full commit SHA."},
          "include_unchanged" => %{
            "type" => "boolean",
            "description" => "Also list unchanged, new and skipped images (default: only changed and removed ones)."
          }
        }),
      "required" => ["account_handle", "project_handle", "git_commit_sha"],
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "commit" => Tuist.MCP.Components.Tools.SnapshotTools.commit_schema(),
        "images" => %{"type" => "array", "items" => Tuist.MCP.Components.Tools.SnapshotTools.image_schema()},
        "truncated" => %{"type" => "boolean"}
      },
      "required" => ["commit", "images", "truncated"],
      "additionalProperties" => false
    }

  alias Tuist.MCP.Components.Tools.SnapshotTools
  alias Tuist.Snapshots

  @max_images 200

  @impl EMCP.Tool
  def description,
    do:
      "Read a commit's snapshots, pooled over its sets, shards and reruns: the verdict and each changed or removed image with temporary URLs (valid #{div(SnapshotTools.url_expires_in(), 60)} minutes) of its new content, its baseline and the pixel diff. After pushing a commit, view them to check that only the screens you meant to change did. A default-branch commit is compared with the previous one that has snapshots (baseline_commit_sha). At most #{@max_images} images."

  def execute(_conn, %{"git_commit_sha" => sha} = args, project) do
    with {:ok, project} <- SnapshotTools.require_snapshots(project),
         {:ok, commit} <- found(Snapshots.get_commit(project, sha)) do
      images =
        project
        |> Snapshots.commit_images(sha)
        |> Enum.filter(&(args["include_unchanged"] == true or &1.status in ["changed", "removed"]))

      {:ok,
       %{
         commit: SnapshotTools.serialize_commit(project, commit),
         images: images |> Enum.take(@max_images) |> Enum.map(&SnapshotTools.serialize_image(project, &1)),
         truncated: length(images) > @max_images
       }}
    end
  end

  defp found({:ok, commit}), do: {:ok, commit}
  defp found({:error, :not_found}), do: {:error, "No snapshots were uploaded for this commit."}
end
