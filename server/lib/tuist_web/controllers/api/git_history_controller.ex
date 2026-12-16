defmodule TuistWeb.API.GitHistoryController do
  @moduledoc """
  The client's side of `Tuist.GitHistory`: the settings that bound how much
  history it collects, which commits and commit listings the server still
  lacks, and their upload. The repository is named by its remote URL, since
  the graph belongs to the repository rather than to the project. Uploads
  only add what is missing and repeating one changes nothing, so a client
  can retry freely.
  """
  use OpenApiSpex.ControllerSpecs
  use TuistWeb, :controller

  alias OpenApiSpex.Schema
  alias Tuist.GitHistory
  alias Tuist.GitHistory.FileChanges
  alias Tuist.GitHistory.Upload
  alias Tuist.Storage
  alias Tuist.TestImpactAnalysis.Runs
  alias Tuist.Tests.Coverage
  alias Tuist.VCS.RemoteURL
  alias TuistWeb.API.Schemas.Error

  plug(TuistWeb.Plugs.CastAndValidate,
    json_render_error_v2: true,
    render_error: TuistWeb.RenderAPIErrorPlug
  )

  plug(TuistWeb.Plugs.LoaderPlug)
  plug(TuistWeb.API.Authorization.AuthorizationPlug, :test)
  # The commit graph is collected on every CI run; a commit's file listing only serves coverage.
  plug(
    TuistWeb.Plugs.RequireCoveragePlug
    when action in [:missing_listings, :upload_listing, :missing_files, :upload_files]
  )

  tags ["Tests"]

  @path_parameters [
    account_handle: [in: :path, type: :string, required: true, description: "The handle of the account."],
    project_handle: [in: :path, type: :string, required: true, description: "The handle of the project."]
  ]

  @sha %Schema{
    type: :string,
    pattern: "^[0-9a-f]{40}([0-9a-f]{24})?$",
    description: "A commit SHA (40 lowercase hex digits, or 64 in a SHA-256 repository)."
  }

  @repository_url %Schema{
    type: :string,
    description:
      "The repository's remote URL (`git remote get-url origin`), which identifies the commit graph: several projects can share one repository and a fork has its own. Credentials in the URL are stripped."
  }

  @object_format %Schema{type: :string, enum: ["sha1", "sha256"], description: "The repository's Git object format."}

  @commits %Schema{
    type: :array,
    maxItems: 10_000,
    items: %Schema{
      type: :object,
      properties: %{
        sha: @sha,
        parents: %Schema{type: :array, items: @sha, maxItems: 128, description: "The parent SHAs, first parent first."},
        committed_at: %Schema{type: :string, format: :"date-time", description: "The committer date."}
      },
      required: [:sha, :parents, :committed_at]
    }
  }

  @branch_heads %Schema{
    type: :array,
    maxItems: 100,
    items: %Schema{
      type: :object,
      properties: %{
        branch: %Schema{type: :string},
        sha: @sha,
        observed_at: %Schema{
          type: :string,
          format: :"date-time",
          description:
            "When the client saw the branch at that commit. An observation older than the one that last moved the branch leaves it where it is. The server's time when absent."
        }
      },
      required: [:branch, :sha]
    },
    description: "The newest commit the client saw on each branch."
  }

  # How many of the client's commits, nearest first, may be offered as bases.
  @history_bases 1_000

  @common_responses %{
    bad_request: {"The repository URL names no repository", "application/json", Error},
    unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
    forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
    not_found: {"The project was not found", "application/json", Error}
  }

  operation(:settings,
    summary: "Get the Git history settings in effect for a project.",
    description:
      "How much repository history the client should collect and upload with a test run: the window in days and commits, the time it may spend deepening a shallow clone, how many commits to send per upload request, and how many files of a commit's tree to list. Server defaults with the project's overrides applied.",
    operation_id: "getGitHistorySettings",
    parameters: @path_parameters,
    responses: %{
      ok:
        {"The settings", "application/json",
         %Schema{
           title: "GitHistorySettings",
           type: :object,
           properties: %{
             window_days: %Schema{type: :integer, description: "How many days back history is collected and kept."},
             window_commits: %Schema{type: :integer, description: "How many commits back history is collected and kept."},
             deepen_budget_seconds: %Schema{
               type: :integer,
               description: "How long the client may spend deepening a shallow clone to find the merge base."
             },
             upload_batch_size: %Schema{type: :integer, description: "How many commits to send per upload request."},
             commit_file_limit: %Schema{
               type: :integer,
               description:
                 "How many files of a commit's tree to list (`uploadCommitListing`); beyond it the listing is marked truncated."
             }
           },
           required: [:window_days, :window_commits, :deepen_budget_seconds, :upload_batch_size, :commit_file_limit]
         }},
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
      not_found: {"The project was not found", "application/json", Error}
    }
  )

  def settings(%{assigns: %{selected_project: project}} = conn, _params) do
    settings = GitHistory.settings(project)

    json(conn, %{
      window_days: settings.window_days,
      window_commits: settings.window_commits,
      deepen_budget_seconds: settings.deepen_budget_seconds,
      upload_batch_size: settings.upload_batch_size,
      commit_file_limit: settings.commit_file_limit
    })
  end

  operation(:missing_commits,
    summary: "Find which commits the server has not stored yet.",
    description:
      "Given the SHAs of the commits a client can see, returns the ones the repository's commit graph lacks, so the client uploads only those.",
    operation_id: "findMissingCommits",
    parameters: @path_parameters,
    request_body:
      {"The SHAs to check", "application/json",
       %Schema{
         title: "MissingCommitsRequest",
         type: :object,
         properties: %{repository_url: @repository_url, shas: %Schema{type: :array, items: @sha, maxItems: 10_000}},
         required: [:repository_url, :shas]
       }},
    responses:
      Map.put(
        @common_responses,
        :ok,
        {"The SHAs the server lacks", "application/json",
         %Schema{
           title: "MissingCommitsResponse",
           type: :object,
           properties: %{missing: %Schema{type: :array, items: @sha}},
           required: [:missing]
         }}
      )
  )

  def missing_commits(%{assigns: %{selected_project: project}, body_params: body} = conn, _params) do
    case repository_id(project, body.repository_url) do
      nil -> bad_request(conn)
      repository_id -> json(conn, %{missing: GitHistory.missing_shas(repository_id, body.shas)})
    end
  end

  operation(:upload_commits,
    summary: "Upload commits to the repository's commit graph.",
    description:
      "Adds commits and their parent edges to the repository's commit graph, oldest first for exact generation numbers, and records the newest commit seen on each given branch. Commits already stored are left untouched, so a repeated upload changes nothing.",
    operation_id: "uploadCommits",
    parameters: @path_parameters,
    request_body:
      {"The commits", "application/json",
       %Schema{
         title: "UploadCommitsRequest",
         type: :object,
         properties: %{
           repository_url: @repository_url,
           object_format: @object_format,
           commits: @commits,
           branch_heads: @branch_heads
         },
         required: [:repository_url, :object_format, :commits]
       }},
    responses: Map.put(@common_responses, :no_content, "The commits were stored")
  )

  def upload_commits(%{assigns: %{selected_project: project}, body_params: body} = conn, _params) do
    case repository_id(project, body.repository_url) do
      nil ->
        bad_request(conn)

      repository_id ->
        record_commits(project, repository_id, body)
        send_resp(conn, :no_content, "")
    end
  end

  defp record_commits(project, repository_id, body) do
    commits =
      Enum.map(body.commits, fn commit ->
        %{sha: commit.sha, parents: commit.parents, committed_at: commit.committed_at}
      end)

    GitHistory.record_commits(repository_id, body.object_format, commits)
    GitHistory.record_branch_heads(repository_id, Map.get(body, :branch_heads) || [], project.default_branch)
  end

  operation(:missing_listings,
    summary: "Find which commits have no file listing stored yet.",
    description:
      "Given commit SHAs, returns the ones whose file listing (every file of the commit's tree with its blob) the server lacks, so a clean checkout uploads it once per commit. The listing is what coverage is measured against, where the project's tracked files are read, and what evidence reuse compares.",
    operation_id: "findMissingCommitListings",
    parameters: @path_parameters,
    request_body:
      {"The SHAs to check", "application/json",
       %Schema{
         title: "MissingCommitListingsRequest",
         type: :object,
         properties: %{repository_url: @repository_url, shas: %Schema{type: :array, items: @sha, maxItems: 1_000}},
         required: [:repository_url, :shas]
       }},
    responses:
      Map.put(
        @common_responses,
        :ok,
        {"The SHAs whose listing the server lacks", "application/json",
         %Schema{
           title: "MissingCommitListingsResponse",
           type: :object,
           properties: %{missing: %Schema{type: :array, items: @sha}},
           required: [:missing]
         }}
      )
  )

  def missing_listings(%{assigns: %{selected_project: project}, body_params: body} = conn, _params) do
    case repository_id(project, body.repository_url) do
      nil ->
        bad_request(conn)

      repository_id ->
        missing = GitHistory.missing_listings(repository_id, body.shas)
        json(conn, %{missing: missing -- Runs.write_file_changes(project, repository_id, missing)})
    end
  end

  operation(:upload_listing,
    summary: "Upload a commit's file listing.",
    description:
      "Stores the files of a commit's tree with their blobs, as `git ls-files --stage` lists them at a clean checkout, capped at the project's `commit_file_limit`. A large listing is sent in several requests; the last one carries `complete: true`, which records the listing as stored. Repeating a request changes nothing.",
    operation_id: "uploadCommitListing",
    parameters: @path_parameters,
    request_body:
      {"The listing", "application/json",
       %Schema{
         title: "UploadCommitListingRequest",
         type: :object,
         properties: %{
           repository_url: @repository_url,
           sha: @sha,
           files: %Schema{
             type: :array,
             maxItems: 20_000,
             items: %Schema{
               type: :object,
               properties: %{
                 path: %Schema{type: :string, description: "Relative to the repository root."},
                 git_blob_id: %Schema{type: :string, description: "The file's blob at the commit."},
                 mode: %Schema{type: :integer, description: "The Git file mode as an integer (33188 for 100644)."}
               },
               required: [:path, :git_blob_id]
             }
           },
           complete: %Schema{type: :boolean, description: "Whether this request ends the listing (true by default)."},
           truncated: %Schema{type: :boolean, description: "Whether the client stopped at the limit."},
           files_count: %Schema{
             type: :integer,
             description: "How many files the whole listing has, sent with the last request."
           }
         },
         required: [:repository_url, :sha, :files]
       }},
    responses: Map.put(@common_responses, :no_content, "The listing was stored")
  )

  def upload_listing(%{assigns: %{selected_project: project}, body_params: body} = conn, _params) do
    case repository_id(project, body.repository_url) do
      nil ->
        bad_request(conn)

      repository_id ->
        files = Enum.map(body.files, &%{path: &1.path, git_blob_id: &1.git_blob_id, mode: Map.get(&1, :mode)})

        opts =
          [complete: Map.get(body, :complete, true), truncated: Map.get(body, :truncated, false)] ++
            case Map.get(body, :files_count) do
              nil -> []
              count -> [files_count: count]
            end

        GitHistory.record_listing(repository_id, body.sha, files, opts)
        send_resp(conn, :no_content, "")
    end
  end

  operation(:missing_files,
    summary: "Find which commits' files the server lacks, and where to upload them.",
    description:
      "Given commit SHAs, returns the ones whose files the server doesn't know, each with the commits it may upload them as a diff from (`bases`, nearest first: commits whose files it knows) and a short-lived URL to PUT the upload to. The client diffs against the base it has that changes the fewest files, or lists the whole tree when it has none, uploads Git's output raw-DEFLATE compressed, and finishes with `uploadCommitFiles`. Replaces `findMissingCommitListings` and `uploadCommitListing`, without a file limit.",
    operation_id: "findMissingCommitFiles",
    parameters: @path_parameters,
    request_body:
      {"The SHAs to check", "application/json",
       %Schema{
         title: "MissingCommitFilesRequest",
         type: :object,
         properties: %{
           repository_url: @repository_url,
           shas: %Schema{type: :array, items: @sha, maxItems: 100},
           parent_shas: %Schema{
             type: :array,
             items: @sha,
             maxItems: 128,
             description: "The parents of the commits, for one the graph doesn't have yet."
           }
         },
         required: [:repository_url, :shas]
       }},
    responses:
      Map.put(
        @common_responses,
        :ok,
        {"The commits whose files the server lacks", "application/json",
         %Schema{
           title: "MissingCommitFilesResponse",
           type: :object,
           properties: %{
             pending: %Schema{
               type: :array,
               items: @sha,
               description:
                 "Commits whose uploaded files the server is still writing: not missing, but not readable yet, so neither to upload again nor to rely on."
             },
             missing: %Schema{
               type: :array,
               items: %Schema{
                 type: :object,
                 properties: %{
                   sha: @sha,
                   bases: %Schema{type: :array, items: @sha, description: "Commits to diff from, nearest first."},
                   storage_key: %Schema{type: :string, description: "The key to send with `uploadCommitFiles`."},
                   upload_url: %Schema{type: :string, description: "A short-lived URL to PUT the upload to."}
                 },
                 required: [:sha, :bases, :storage_key, :upload_url]
               }
             }
           },
           required: [:missing]
         }}
      )
  )

  def missing_files(%{assigns: %{selected_project: project}, body_params: body} = conn, _params) do
    case repository_id(project, body.repository_url) do
      nil ->
        bad_request(conn)

      repository_id ->
        {missing, pending} = missing_files(project, repository_id, body.shas, Map.get(body, :parent_shas) || [])
        json(conn, %{missing: missing, pending: pending})
    end
  end

  # The commits whose files the server lacks, each with its bases and an
  # upload URL, and those whose uploaded diff's write is still queued
  # (`GitHistory.pending_files/2`): not missing, but not readable yet.
  defp missing_files(project, repository_id, shas, parents, history \\ []) do
    missing = GitHistory.missing_listings(repository_id, shas)
    missing = missing -- Runs.write_file_changes(project, repository_id, missing)

    entries =
      Enum.map(missing, fn sha ->
        key = Upload.storage_key(project)

        %{
          sha: sha,
          bases: FileChanges.bases(repository_id, sha, parents, history: history),
          storage_key: key,
          upload_url: Storage.generate_upload_url(key, project.account)
        }
      end)

    {entries, GitHistory.pending_files(repository_id, shas -- missing)}
  end

  operation(:upload_files,
    summary: "Store a commit's files from an upload.",
    description:
      "Stores the files of a commit from the upload `findMissingCommitFiles` gave a URL for: `git diff --raw -z --no-renames --no-abbrev <base_sha> <sha>` against one of the offered bases, or, without `base_sha`, `git ls-tree -r -z --full-tree <sha>`, raw-DEFLATE compressed. `written` means the commit's files are known; `queued` that a job finishes writing them; `rejected` that the diff no longer applies to the base's files, and the client uploads the tree instead.",
    operation_id: "uploadCommitFiles",
    parameters: @path_parameters,
    request_body:
      {"The upload", "application/json",
       %Schema{
         title: "UploadCommitFilesRequest",
         type: :object,
         properties: %{
           repository_url: @repository_url,
           sha: @sha,
           storage_key: %Schema{type: :string},
           base_sha: %Schema{description: "The commit the upload is a diff from; absent for a whole tree.", type: :string}
         },
         required: [:repository_url, :sha, :storage_key]
       }},
    responses:
      Map.merge(@common_responses, %{
        ok:
          {"What became of the upload", "application/json",
           %Schema{
             title: "UploadCommitFilesResponse",
             type: :object,
             properties: %{
               status: %Schema{type: :string, description: "`written`, `queued` or `rejected`."},
               reason: %Schema{type: :string}
             },
             required: [:status]
           }},
        unprocessable_entity: {"The upload can't be read", "application/json", Error}
      })
  )

  def upload_files(%{assigns: %{selected_project: project}, body_params: body} = conn, _params) do
    case repository_id(project, body.repository_url) do
      nil ->
        bad_request(conn)

      repository_id ->
        case store_files(project, repository_id, body) do
          {:invalid, message} -> unprocessable(conn, message)
          {status, reason} -> json(conn, Map.reject(%{status: status, reason: reason}, &is_nil(elem(&1, 1))))
        end
    end
  end

  # `{status, reason}`: `written`, `queued` or `rejected` (with its reason),
  # or `{:invalid, message}` for a key that isn't the project's or an upload
  # that doesn't parse.
  defp store_files(project, repository_id, %{sha: sha, storage_key: key} = files) do
    base_sha = Map.get(files, :base_sha)

    if Upload.storage_key?(project, key) do
      kind = if base_sha, do: :diff, else: :tree

      result =
        Upload.with_entries(key, project.account, kind, fn entries ->
          repository_id
          |> GitHistory.record_upload(sha, entries, base_sha, key)
          |> keep_upload(repository_id, key)
        end)

      case result do
        :rejected -> {"rejected", "the diff doesn't apply to the base's files"}
        status when status in [:written, :queued] -> {Atom.to_string(status), nil}
        {:error, reason} -> {:invalid, "the upload could not be read: #{inspect(reason)}"}
      end
    else
      {:invalid, "storage_key is not one this project was given"}
    end
  rescue
    error in ArgumentError -> {:invalid, "the upload could not be read: #{Exception.message(error)}"}
  end

  # A write a job finishes reads the upload again, and so does the write of a
  # commit that moves later: an upload staged for the commit is kept until
  # the listing retention deletes it.
  defp keep_upload(:queued, _repository_id, _key), do: {:keep, :queued}

  defp keep_upload(:written, repository_id, key),
    do: if(GitHistory.upload_staged?(repository_id, key), do: {:keep, :written}, else: :written)

  defp keep_upload(result, _repository_id, _key), do: result

  operation(:missing,
    summary: "Find which commits and which commit files the server lacks, in one request.",
    description:
      "`findMissingCommits` and `findMissingCommitFiles` in one request: the SHAs among `shas` the repository's commit graph lacks and, when `files_sha` is given and the project measures coverage, whether the server lacks that commit's files, with the commits it may upload them as a diff from and a short-lived URL to PUT the upload to. The bases are found from the graph and, for a commit whose parents the graph doesn't have yet, among the known commits of `shas`, which the client lists nearest first. Finish with `uploadGitHistory`.",
    operation_id: "findMissingGitHistory",
    parameters: @path_parameters,
    request_body:
      {"The commits to check", "application/json",
       %Schema{
         title: "MissingGitHistoryRequest",
         type: :object,
         properties: %{
           repository_url: @repository_url,
           shas: %Schema{
             type: :array,
             items: @sha,
             description:
               "The commits the client can see, nearest first: at most the project's `window_commits` (`getGitHistorySettings`), in one request."
           },
           files_sha: %{@sha | description: "The commit whose files the client would upload: the checkout's."},
           parent_shas: %Schema{
             type: :array,
             items: @sha,
             maxItems: 128,
             description: "The parents of `files_sha`, for a commit the graph doesn't have yet."
           }
         },
         required: [:repository_url, :shas]
       }},
    responses:
      Map.put(
        Map.put(
          @common_responses,
          :unprocessable_entity,
          {"More commits than the project's window_commits", "application/json", Error}
        ),
        :ok,
        {"What the server lacks", "application/json",
         %Schema{
           title: "MissingGitHistoryResponse",
           type: :object,
           properties: %{
             missing_commits: %Schema{type: :array, items: @sha},
             pending_files: %Schema{
               type: :array,
               items: @sha,
               description:
                 "`files_sha` when the server is still writing the files uploaded for it: not missing, but not readable yet."
             },
             missing_files: %Schema{
               type: :array,
               description:
                 "`files_sha` with its bases and upload URL when the server lacks its files; empty when it has them, when no `files_sha` was given, or when the project doesn't measure coverage.",
               items: %Schema{
                 type: :object,
                 properties: %{
                   sha: @sha,
                   bases: %Schema{type: :array, items: @sha, description: "Commits to diff from, nearest first."},
                   storage_key: %Schema{type: :string, description: "The key to send with `uploadGitHistory`."},
                   upload_url: %Schema{type: :string, description: "A short-lived URL to PUT the upload to."}
                 },
                 required: [:sha, :bases, :storage_key, :upload_url]
               }
             }
           },
           required: [:missing_commits, :missing_files]
         }}
      )
  )

  # The commit graph serves every project; a commit's files only coverage.
  def missing(%{assigns: %{selected_project: project}, body_params: body} = conn, _params) do
    case repository_id(project, body.repository_url) do
      nil ->
        bad_request(conn)

      repository_id ->
        within_window(conn, project, body.shas, fn -> missing_response(conn, project, repository_id, body) end)
    end
  end

  defp missing_response(conn, project, repository_id, body) do
    files_sha = Map.get(body, :files_sha)

    {missing_files, pending_files} =
      if files_sha && Coverage.supported?(project) do
        history = Enum.take(body.shas, @history_bases)
        missing_files(project, repository_id, [files_sha], Map.get(body, :parent_shas) || [], history)
      else
        {[], []}
      end

    json(conn, %{
      missing_commits: GitHistory.missing_shas(repository_id, body.shas),
      missing_files: missing_files,
      pending_files: pending_files
    })
  end

  # The combined endpoints take the whole history in one request, which the
  # client collects up to the project's `window_commits`.
  defp within_window(conn, project, list, fun) do
    limit = GitHistory.settings(project).window_commits

    if length(list) <= limit,
      do: fun.(),
      else: unprocessable(conn, "more than the project's window_commits (#{limit}) commits")
  end

  operation(:upload,
    summary: "Upload commits, branch heads and a commit's files, in one request.",
    description:
      "`uploadCommits` and `uploadCommitFiles` in one request. The commits and branch heads are stored first, so the commit whose files follow has its place in the graph. `files` names the upload `findMissingGitHistory` gave a URL for: `git diff --raw -z --no-renames --no-abbrev <base_sha> <sha>` against one of the offered bases, or, without `base_sha`, `git ls-tree -r -z --full-tree <sha>`, raw-DEFLATE compressed. `files_status` is `written` when the commit's files are known, `queued` when a job finishes writing them, `rejected` when the diff no longer applies to the base's files (upload the tree instead), and `invalid` when the upload can't be read; it's absent without `files` or for a project that doesn't measure coverage. The commits are stored whatever becomes of the files.",
    operation_id: "uploadGitHistory",
    parameters: @path_parameters,
    request_body:
      {"The commits and files", "application/json",
       %Schema{
         title: "UploadGitHistoryRequest",
         type: :object,
         properties: %{
           repository_url: @repository_url,
           object_format: @object_format,
           commits: %{@commits | maxItems: nil, description: "At most the project's `window_commits`, in one request."},
           branch_heads: @branch_heads,
           files: %Schema{
             type: :object,
             properties: %{
               sha: @sha,
               storage_key: %Schema{type: :string},
               base_sha: %Schema{
                 description: "The commit the upload is a diff from; absent for a whole tree.",
                 type: :string
               }
             },
             required: [:sha, :storage_key]
           }
         },
         required: [:repository_url, :object_format, :commits]
       }},
    responses:
      Map.put(
        Map.put(
          @common_responses,
          :unprocessable_entity,
          {"More commits than the project's window_commits", "application/json", Error}
        ),
        :ok,
        {"What was stored", "application/json",
         %Schema{
           title: "UploadGitHistoryResponse",
           type: :object,
           properties: %{
             files_status: %Schema{type: :string, description: "`written`, `queued`, `rejected` or `invalid`."},
             files_reason: %Schema{type: :string}
           }
         }}
      )
  )

  defp uploaded_files(project, repository_id, %{} = files) do
    if Coverage.supported?(project) do
      case store_files(project, repository_id, files) do
        {:invalid, message} -> %{files_status: "invalid", files_reason: message}
        {status, reason} -> %{files_status: status, files_reason: reason}
      end
    else
      %{}
    end
  end

  defp uploaded_files(_project, _repository_id, nil), do: %{}

  def upload(%{assigns: %{selected_project: project}, body_params: body} = conn, _params) do
    case repository_id(project, body.repository_url) do
      nil ->
        bad_request(conn)

      repository_id ->
        within_window(conn, project, body.commits, fn ->
          record_commits(project, repository_id, body)
          response = uploaded_files(project, repository_id, Map.get(body, :files))
          json(conn, Map.reject(response, &is_nil(elem(&1, 1))))
        end)
    end
  end

  defp unprocessable(conn, message), do: conn |> put_status(:unprocessable_entity) |> json(%{message: message})

  defp repository_id(project, url), do: GitHistory.repository_id(project.account_id, RemoteURL.strip_credentials(url))

  defp bad_request(conn) do
    conn |> put_status(:bad_request) |> json(%{message: "repository_url does not name a repository"})
  end
end
