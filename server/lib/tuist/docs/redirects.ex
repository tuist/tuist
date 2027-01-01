defmodule Tuist.Docs.Redirects do
  @moduledoc """
  Source of truth for documentation URL redirects.

  Rules are evaluated against the logical docs path, the portion after
  `/<locale>/docs`.
  """

  alias Tuist.Docs.Paths

  @docs_path_regex ~r{^/(?<locale>[^/]+)/docs(?<rest>/.*)?$}

  @page_path_regex ~r{^/(?<locale>[^/]+)/(?<representation>docs|docs-markdown)(?<page>/.+)$}

  # Retired pages that were published in several languages, both as HTML and as
  # Markdown. Every combination redirects to the same language and representation.
  @retired_pages %{
    "/guides/get-started/once-project" => "/guides/get-started/struo-project",
    "/guides/features/cache/once" => "/guides/features/cache/struo",
    "/guides/features/build-insights/once" => "/guides/features/build-insights/struo",
    "/guides/features/test-insights/once" => "/guides/features/test-insights/struo",
    "/guides/features/test-insights/flaky-tests/once" => "/guides/features/test-insights/flaky-tests/struo",
    "/guides/features/test-sharding/once" => "/guides/features/test-sharding/struo",
    "/guides/features/previews/once" => "/guides/features/previews/struo",
    "/guides/features/runners/once" => "/guides/features/runners/struo",
    "/guides/cache/architecture" => "/guides/features/cache/self-hosting",
    "/cli/release-channels" => "/cli/release/channels",
    "/guides/server/self-host/release-channels" => "/guides/server/self-host/release/channels"
  }

  @rules [
    {:exact, "/guides/features/checks", "/guides/features/workflows"},

    # Release navigation
    {:exact, "/cli/release-channels/calendar", "/cli/release/calendar"},
    {:exact, "/guides/server/self-host/release-channels/calendar", "/guides/server/self-host/release/calendar"},

    # Legacy docs.tuist.io pages
    {:exact, "/documentation/tuist/installation", "/guides/install-tuist"},
    {:exact, "/documentation/tuist/project-structure", "/guides/features/projects/directory-structure"},
    {:exact, "/documentation/tuist/command-line-interface", "/cli"},
    {:exact, "/documentation/tuist/dependencies", "/guides/features/projects/dependencies"},
    {:exact, "/documentation/tuist/sharing-code-across-manifests", "/guides/features/projects/code-sharing"},
    {:exact, "/documentation/tuist/synthesized-files", "/guides/features/projects/synthesized-files"},
    {:exact, "/documentation/tuist/migration-guidelines", "/guides/features/projects/adoption/migrate/xcode-project"},
    {:exact, "/documentation/tuist/generation-environment", "/guides/features/projects/dynamic-configuration"},
    {:exact, "/documentation/tuist/using-plugins", "/guides/features/projects/plugins"},
    {:exact, "/documentation/tuist/creating-plugins", "/guides/features/projects/plugins"},
    {:exact, "/documentation/tuist/task", "/guides/features/projects/plugins"},
    {:exact, "/documentation/tuist/tuist-cloud", "/"},
    {:exact, "/documentation/tuist/tuist-cloud-get-started", "/"},
    {:exact, "/documentation/tuist/binary-caching", "/guides/features/cache"},
    {:exact, "/documentation/tuist/selective-testing", "/guides/features/selective-testing"},
    {:exact, "/documentation/tuist/get-started-as-contributor", "/contributors/code"},
    {:exact, "/documentation/tuist/manifesto", "/contributors/principles"},
    {:exact, "/documentation/tuist/code-reviews", "/contributors/code-reviews"},
    {:exact, "/documentation/tuist/reporting-bugs", "/contributors/issue-reporting"},
    {:exact, "/documentation/tuist/championing-projects", "/contributors/code"},
    {:prefix_discard, "/documentation/tuist/", "/"},

    # Legacy tutorials
    {:exact, "/tutorials/tuist-tutorials", "/tutorials/xcode/create-a-generated-project"},
    {:exact, "/tutorials/tuist/install", "/tutorials/xcode/create-a-generated-project"},
    {:exact, "/tutorials/tuist/create-project", "/tutorials/xcode/create-a-generated-project"},
    {:exact, "/tutorials/tuist/external-dependencies", "/tutorials/xcode/create-a-generated-project"},
    {:exact, "/tutorials/tuist-cloud-tutorials", "/guides/server/self-host/server"},
    {:exact, "/tutorials/tuist/enterprise-infrastructure-requirements", "/guides/server/self-host/server"},
    {:exact, "/tutorials/tuist/enterprise-environment", "/guides/server/self-host/server"},
    {:exact, "/tutorials/tuist/enterprise-deployment", "/guides/server/self-host/server"},

    # Tuist 1-3 docs.tuist.io and tuist.io/docs pages, still linked from third-party tutorials
    {:exact, "/usage/get-started", "/tutorials/xcode/create-a-generated-project"},
    {:exact, "/tutorial/get-started", "/tutorials/xcode/create-a-generated-project"},
    {:exact, "/usage/helpers", "/guides/features/projects/code-sharing"},
    {:exact, "/manifests/project", "/guides/features/projects/manifests"},
    {:exact, "/manifests/config", "/guides/features/projects/manifests"},
    {:exact, "/commands/generate", "/cli/generate"},
    {:exact, "/plugins/using-plugins", "/guides/features/projects/plugins"},
    {:exact, "/plugins/creating-plugins", "/guides/features/projects/plugins"},
    {:exact, "/guides/dependencies", "/guides/features/projects/dependencies"},
    {:exact, "/guides/third-party-dependencies", "/guides/features/projects/dependencies"},
    {:exact, "/guides/adopting-tuist", "/guides/features/projects/adoption/migrate/xcode-project"},
    {:exact, "/building-at-scale/microfeatures", "/guides/features/projects/tma-architecture"},
    {:exact, "/building-at-scale/caching", "/guides/features/cache"},

    # Legacy guide structure
    {:exact, "/contributors/get-started", "/contributors/code"},
    {:exact, "/guide/scale/ufeatures-architecture.html", "/guides/features/projects/tma-architecture"},
    {:exact, "/guide/scale/ufeatures-architecture", "/guides/features/projects/tma-architecture"},
    {:exact, "/guide/introduction/cost-of-convenience", "/guides/features/projects/cost-of-convenience"},
    {:exact, "/guide/introduction/installation", "/guides/install-tuist"},
    {:exact, "/guide/introduction/adopting-tuist/new-project", "/guides/features/projects/adoption/new-project"},
    {:exact, "/guide/introduction/adopting-tuist/swift-package", "/guides/features/projects/adoption/swift-package"},
    {:exact, "/guide/introduction/adopting-tuist/migrate-from-xcodeproj",
     "/guides/features/projects/adoption/migrate/xcode-project"},
    {:exact, "/guide/introduction/adopting-tuist/migrate-local-swift-packages",
     "/guides/features/projects/adoption/migrate/swift-package"},
    {:exact, "/guide/introduction/adopting-tuist/migrate-from-xcodegen",
     "/guides/features/projects/adoption/migrate/xcodegen-project"},
    {:exact, "/guide/introduction/adopting-tuist/migrate-from-bazel",
     "/guides/features/projects/adoption/migrate/bazel-project"},
    {:exact, "/guide/introduction/from-v3-to-v4", "/references/migrations/from-v3-to-v4"},
    {:exact, "/guide/project/manifests", "/guides/features/projects/manifests"},
    {:exact, "/guide/project/directory-structure", "/guides/features/projects/directory-structure"},
    {:exact, "/guide/project/editing", "/guides/features/projects/editing"},
    {:exact, "/guide/project/dependencies", "/guides/features/projects/dependencies"},
    {:exact, "/guide/project/code-sharing", "/guides/features/projects/code-sharing"},
    {:exact, "/guide/project/synthesized-files", "/guides/features/projects/synthesized-files"},
    {:exact, "/guide/project/dynamic-configuration", "/guides/features/projects/dynamic-configuration"},
    {:exact, "/guide/project/templates", "/guides/features/projects/templates"},
    {:exact, "/guide/project/plugins", "/guides/features/projects/plugins"},
    {:exact, "/guide/automation/generate", "/"},
    {:exact, "/guide/automation/build", "/guides/features/cache"},
    {:exact, "/guide/automation/test", "/guides/features/selective-testing"},
    {:exact, "/guide/automation/run", "/cli"},
    {:exact, "/guide/automation/graph", "/cli"},
    {:exact, "/guide/automation/clean", "/cli"},
    {:exact, "/guide/scale/tma-architecture", "/guides/features/projects/tma-architecture"},

    # Legacy cloud pages
    {:exact, "/cloud/what-is-cloud", "/"},
    {:exact, "/cloud/get-started", "/"},
    {:exact, "/cloud/binary-caching", "/guides/features/cache"},
    {:exact, "/cloud/selective-testing", "/guides/features/selective-testing"},
    {:exact, "/cloud/hashing", "/guides/features/projects/hashing"},
    {:exact, "/cloud/on-premise", "/guides/server/self-host/server"},
    {:exact, "/cloud/on-premise/metrics", "/guides/server/self-host/telemetry"},

    # Examples and project description references
    {:exact, "/guides/examples/generated-projects", "/references/examples/generated-projects"},
    {:exact, "/references/examples", "/references/examples/generated-projects"},
    {:exact, "/references/examples/xcode_app", "/references/examples/generated-projects/xcode_app"},
    {:prefix, "/reference/examples/", "/references/examples/generated-projects/"},
    {:prefix, "/guides/examples/generated-projects/", "/references/examples/generated-projects/"},
    {:exact_absolute, "/reference/project-description",
     "https://projectdescription.tuist.dev/documentation/projectdescription"},
    {:exact_absolute, "/references/project-description",
     "https://projectdescription.tuist.dev/documentation/projectdescription"},
    {:prefix_discard_absolute, "/reference/project-description/",
     "https://projectdescription.tuist.dev/documentation/projectdescription"},
    {:prefix_discard_absolute, "/references/project-description/",
     "https://projectdescription.tuist.dev/documentation/projectdescription"},

    # VitePress docs reorganizations
    {:exact, "/guides/develop/workflows", "/guides/integrations/continuous-integration"},
    {:exact, "/guides/dashboard/on-premise/install", "/guides/server/self-host/server"},
    {:exact, "/guides/dashboard/on-premise/metrics", "/guides/server/self-host/telemetry"},
    {:exact, "/guides/start/new-project", "/guides/features/projects/adoption/new-project"},
    {:exact, "/guides/start/swift-package", "/guides/features/projects/adoption/swift-package"},
    {:exact, "/guides/start/migrate/xcode-project", "/guides/features/projects/adoption/migrate/xcode-project"},
    {:exact, "/guides/start/migrate/swift-package", "/guides/features/projects/adoption/migrate/swift-package"},
    {:exact, "/guides/start/migrate/xcodegen-project", "/guides/features/projects/adoption/migrate/xcodegen-project"},
    {:exact, "/guides/start/migrate/bazel-project", "/guides/features/projects/adoption/migrate/bazel-project"},
    {:exact, "/guides/develop/build/cache", "/guides/features/cache"},
    {:exact, "/guides/develop/build/registry", "/guides/features/package-registries/swift"},
    {:exact, "/guides/features/bundle-size", "/guides/features/bundle-insights"},
    {:exact, "/guides/get-started/observability", "/guides/get-started"},
    {:exact, "/guides/get-started/optimization", "/guides/get-started"},
    {:exact, "/guides/get-started/tuist-runners", "/guides/get-started"},
    {:exact, "/guides/get-started/ask", "/guides/get-started"},
    {:exact, "/guides/features/runners/github-actions", "/guides/features/runners/ci-providers/github-actions"},
    {:exact, "/guides/features/runners/buildkite", "/guides/features/runners/ci-providers/buildkite"},
    {:exact, "/guides/features/runners/gitlab-ci", "/guides/features/runners/ci-providers/gitlab-ci"},
    {:exact, "/guides/features/selective-testing/generated-projects",
     "/guides/features/selective-testing/generated-xcode-project"},
    # Translations outlived these English pages; Xcode projects without generation lost selective testing.
    {:exact, "/guides/features/selective-testing/generated-project",
     "/guides/features/selective-testing/generated-xcode-project"},
    {:exact, "/guides/features/selective-testing/xcode-project", "/guides/features/selective-testing"},
    {:exact, "/guides/features/test-sharding/generated-projects",
     "/guides/features/test-sharding/generated-xcode-project"},
    {:exact, "/guides/features/build-insights/generated-projects",
     "/guides/features/build-insights/generated-xcode-project"},
    {:exact, "/guides/features/test-insights/flaky-tests/generated-projects",
     "/guides/features/test-insights/flaky-tests/generated-xcode-project"},
    {:exact, "/guides/features/registry", "/guides/features/package-registries/swift"},
    {:exact, "/guides/features/registry/xcode-project", "/guides/features/package-registries/swift/xcode-project"},
    {:exact, "/guides/features/registry/generated-project",
     "/guides/features/package-registries/swift/generated-project"},
    {:exact, "/guides/features/registry/xcodeproj-integration",
     "/guides/features/package-registries/swift/xcodeproj-integration"},
    {:exact, "/guides/features/registry/swift-package", "/guides/features/package-registries/swift/swift-package"},
    {:exact, "/guides/features/registry/continuous-integration",
     "/guides/features/package-registries/swift/continuous-integration"},
    {:exact, "/guides/develop/test/smart-runner", "/guides/features/selective-testing"},
    {:exact, "/guides/develop/test/selective-testing", "/guides/features/selective-testing"},
    {:exact, "/guides/develop/inspect/implicit-dependencies", "/guides/features/projects/inspect/implicit-dependencies"},
    {:exact, "/guides/develop/automate/continuous-integration", "/guides/integrations/continuous-integration"},
    {:exact, "/guides/develop/automate/workflows", "/guides/integrations/continuous-integration"},
    {:exact, "/guides/automate/workflows", "/guides/integrations/continuous-integration"},
    {:exact, "/guides/integrations/sso", "/guides/integrations/authentication/sso"},
    {:exact, "/guides/develop/selective-testing/xcodebuild", "/guides/features/selective-testing"},
    {:exact, "/guides/features/mcp", "/guides/features/agentic-coding/mcp"},
    {:exact, "/guides/features/agentic-building/mcp", "/guides/features/agentic-coding/mcp"},
    {:exact, "/guides/server/self-host/control-plane", "/guides/server/self-host/server"},
    {:exact, "/guides/server/self-host/install", "/guides/server/self-host/server"},
    {:exact, "/guides/server/self-host/kura", "/guides/features/cache/self-hosting"},
    {:exact, "/guides/environments/continuous-integration", "/guides/integrations/continuous-integration"},
    {:exact, "/guides/environments/automate/continuous-integration", "/guides/integrations/continuous-integration"},
    {:prefix_discard, "/guides/automate/", "/guides/integrations/continuous-integration"},
    {:prefix, "/guides/develop/", "/guides/features/"},
    {:exact, "/server/introduction/accounts-and-projects", "/guides/server/accounts-and-projects"},
    {:exact, "/server/introduction/authentication", "/guides/server/authentication"},
    {:exact, "/server/introduction/integrations", "/guides/integrations/gitforge/github"},
    {:exact, "/server/on-premise/install", "/guides/server/self-host/server"},
    {:exact, "/server/on-premise/metrics", "/guides/server/self-host/telemetry"},
    {:exact, "/guides/server/install", "/guides/server/self-host/server"},
    {:exact, "/guides/server/metrics", "/guides/server/self-host/telemetry"},
    {:exact, "/server", "/guides/server/accounts-and-projects"},
    {:exact, "/guides/quick-start/install-tuist", "/guides/install-tuist"},
    {:exact, "/tutorials/xcode/install-tuist", "/guides/install-tuist"},
    {:exact, "/tutorials/install-tuist", "/guides/install-tuist"},
    {:exact, "/guides/quick-start/get-started", "/tutorials/xcode/create-a-generated-project"},
    {:exact, "/guides/quick-start/add-dependencies", "/tutorials/xcode/create-a-generated-project"},
    {:exact, "/guides/quick-start/gather-insights", "/tutorials/xcode/create-a-generated-project"},
    {:exact, "/guides/quick-start/create-a-project", "/tutorials/xcode/create-a-generated-project"},
    {:exact, "/guides/quick-start/optimize-workflows", "/tutorials/xcode/create-a-generated-project"},
    {:exact, "/tutorials/xcode/get-started", "/tutorials/xcode/create-a-generated-project"},
    {:exact, "/tutorials/xcode/add-dependencies", "/tutorials/xcode/create-a-generated-project"},
    {:exact, "/tutorials/xcode/gather-insights", "/tutorials/xcode/create-a-generated-project"},
    {:exact, "/guides/features/insights", "/guides/features/build-insights"},
    {:exact, "/guides/features/insights/xcode-cache", "/guides/features/build-insights/xcode"},
    {:exact, "/guides/features/insights/gradle-cache", "/guides/features/build-insights/gradle"},
    {:exact, "/contributors/translate", "/contributors/languages"},
    {:exact, "/cli/logging", "/cli/debugging"},
    {:exact, "/guides/features/runners/getting-started", "/guides/features/runners/github-actions"}
  ]

  def rules, do: @rules

  def resolve(request_path, query_string \\ "")

  def resolve(request_path, query_string) when is_binary(request_path) do
    with %{"locale" => locale, "representation" => representation, "page" => page} <-
           Regex.named_captures(@page_path_regex, request_path),
         {:ok, destination} <- Map.fetch(@retired_pages, page) do
      {:ok, append_query_string("/#{locale}/#{representation}#{destination}", query_string)}
    else
      _ -> resolve_legacy(request_path, query_string)
    end
  end

  defp resolve_legacy(request_path, query_string) do
    case Regex.named_captures(@docs_path_regex, request_path) do
      %{"locale" => locale, "rest" => rest} ->
        rest = rest || ""

        case resolve_logical_path(rest, MapSet.new()) do
          :none ->
            :none

          {:logical, new_rest} ->
            {:ok, build_docs_path(locale, new_rest, query_string)}

          {:absolute, new_path} ->
            {:ok, append_query_string(new_path, query_string)}
        end

      nil ->
        :none
    end
  end

  defp resolve_logical_path(path, seen) do
    if MapSet.member?(seen, path) do
      {:logical, path}
    else
      case apply_rules(path) do
        :none ->
          if MapSet.size(seen) == 0, do: :none, else: {:logical, path}

        {:logical, new_path} ->
          resolve_logical_path(new_path, MapSet.put(seen, path))

        {:absolute, new_path} ->
          {:absolute, new_path}
      end
    end
  end

  defp apply_rules(path) do
    Enum.find_value(@rules, :none, &apply_rule(path, &1))
  end

  defp apply_rule(path, {:exact, from, to}) when path == from, do: {:logical, to}
  defp apply_rule(path, {:exact_absolute, from, to}) when path == from, do: {:absolute, to}

  defp apply_rule(path, {:prefix, from, to}) do
    case path do
      ^from <> suffix -> {:logical, to <> suffix}
      _ -> false
    end
  end

  defp apply_rule(path, {:prefix_discard, from, to}) do
    case path do
      ^from <> _suffix -> {:logical, to}
      _ -> false
    end
  end

  defp apply_rule(path, {:prefix_discard_absolute, from, to}) do
    case path do
      ^from <> _suffix -> {:absolute, to}
      _ -> false
    end
  end

  defp apply_rule(_path, _rule), do: false

  defp build_docs_path(locale, rest, query_string) do
    locale
    |> Paths.public_path(rest)
    |> append_query_string(query_string)
  end

  defp append_query_string(path, ""), do: path
  defp append_query_string(path, query_string), do: "#{path}?#{query_string}"
end
