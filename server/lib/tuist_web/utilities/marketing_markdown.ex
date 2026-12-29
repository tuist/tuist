defmodule TuistWeb.Utilities.MarketingMarkdown do
  @moduledoc """
  English marketing decision guides and unchanged policy sources.

  Problem, comparison, and build-system guides are also English-only browser
  pages rendered from the same Markdown, with links to Markdown representations
  pointed at their HTML counterparts.

  Keep capabilities and constraints aligned with the corresponding HTML and
  feature documentation. Individual articles retain HTML-to-Markdown negotiation;
  legal documents retain their original wording rather than a marketing summary.
  """

  alias Tuist.Marketing.Blog
  alias Tuist.Marketing.Changelog
  alias Tuist.Marketing.Customers
  alias Tuist.Marketing.MDExConverter
  alias Tuist.Marketing.Newsletter
  alias TuistWeb.Marketing.MarketingHTML

  @catalog_limit 20

  @guide_directory Path.expand("../../../priv/marketing/agents", __DIR__)
  @guide_patterns [
    Path.join(@guide_directory, "[a-z]*.md"),
    Path.join(@guide_directory, "solutions/[a-z]*.md"),
    Path.join(@guide_directory, "compare/[a-z]*.md"),
    Path.join(@guide_directory, "build-systems/[a-z]*.md"),
    Path.join(@guide_directory, "runners/[a-z]*.md"),
    Path.join(@guide_directory, "switch/[a-z]*.md")
  ]
  @policy_pattern Path.expand("../../../priv/marketing/pages/*.md", __DIR__)
  @patterns [@policy_pattern | @guide_patterns]
  @paths @patterns |> Enum.flat_map(&Path.wildcard/1) |> Enum.sort()
  @paths_digest :erlang.md5(@paths)

  for path <- @paths do
    @external_resource path
  end

  @policies Map.new(Path.wildcard(@policy_pattern), fn path ->
              [frontmatter, body] =
                path
                |> File.read!()
                |> String.replace_prefix("---\n", "")
                |> String.split("\n---\n", parts: 2)

              title = YamlElixir.read_from_string!(frontmatter)["title"]
              {"/" <> Path.basename(path, ".md"), "# #{title}\n\n" <> body}
            end)

  @guides Map.new(Enum.flat_map(@guide_patterns, &Path.wildcard/1), fn path ->
            slug = path |> Path.relative_to(@guide_directory) |> String.trim_trailing(".md")

            route =
              case slug do
                "home" -> "/"
                "compare/index" -> "/compare"
                "build-systems/index" -> "/build-systems"
                _ -> "/" <> slug
              end

            {route, File.read!(path)}
          end)

  @pages Map.merge(@policies, @guides)

  @decision_guides @guides
                   |> Enum.filter(fn {path, _markdown} ->
                     path in ["/compare", "/build-systems"] or
                       String.starts_with?(path, ["/solutions/", "/compare/", "/build-systems/", "/runners/"])
                   end)
                   |> Map.new(fn {path, markdown} ->
                     [heading, description | _rest] = String.split(markdown, "\n\n")
                     {path, %{path: path, title: String.trim_leading(heading, "# "), description: description}}
                   end)

  # Browser pages for the decision guides, rendered from the same Markdown.
  # The page template renders the title, and links to Markdown representations
  # point at their HTML counterparts instead.
  @guide_pages Map.new(@decision_guides, fn {path, guide} ->
                 [_heading, body] = String.split(@guides[path], "\n\n", parts: 2)

                 body =
                   body
                   |> then(&Regex.replace(~r{\]\(/marketing-markdown/?}, &1, "](/"))
                   |> then(&Regex.replace(~r|\]\((/[a-z]{2})/docs-markdown/|, &1, "](\\1/docs/"))

                 {html, _template} = MDExConverter.compile_markdown(body, path, false)

                 last_updated =
                   case Regex.run(~r/(?:checked|reviewed) on \*\*(\d{4}-\d{2}-\d{2})\*\*/, body) do
                     [_match, date] -> Date.from_iso8601!(date)
                     nil -> nil
                   end

                 head_description =
                   ~r/\[([^\]]+)\]\([^)]+\)/
                   |> Regex.replace(guide.description, "\\1")
                   |> String.replace(["**", "`"], "")

                 # FAQPage structured data comes from the rendered FAQ section,
                 # so it always matches what readers see: each `###` question
                 # under `## Frequently asked questions` and the blocks up to
                 # the next question.
                 faqs =
                   html
                   |> Floki.parse_fragment!()
                   |> Enum.filter(&is_tuple/1)
                   |> Enum.drop_while(&(not (elem(&1, 0) == "h2" and Floki.text(&1) == "Frequently asked questions")))
                   |> Enum.drop(1)
                   |> Enum.take_while(&(elem(&1, 0) != "h2"))
                   |> Enum.drop_while(&(elem(&1, 0) != "h3"))
                   |> Enum.chunk_while(
                     [],
                     fn
                       {"h3", _, _} = question, [] -> {:cont, [question]}
                       {"h3", _, _} = question, chunk -> {:cont, Enum.reverse(chunk), [question]}
                       node, chunk -> {:cont, [node | chunk]}
                     end,
                     fn
                       [] -> {:cont, []}
                       chunk -> {:cont, Enum.reverse(chunk), []}
                     end
                   )
                   |> Enum.map(fn [question | answer] ->
                     {Floki.text(question), Enum.map_join(answer, " ", &Floki.raw_html/1)}
                   end)

                 {path,
                  Map.merge(guide, %{
                    slug: path,
                    body: html,
                    head_description: head_description,
                    last_updated: last_updated,
                    faqs: faqs,
                    logo: nil
                  })}
               end)

  def __mix_recompile__? do
    @patterns |> Enum.flat_map(&Path.wildcard/1) |> Enum.sort() |> :erlang.md5() != @paths_digest
  end

  def __phoenix_recompile__?, do: __mix_recompile__?()

  def paths, do: @pages |> Map.keys() |> Enum.sort()
  def guide_paths, do: @guides |> Map.keys() |> Enum.sort()

  def decision_guides do
    @decision_guides
    |> Map.values()
    |> Enum.sort_by(& &1.path)
    |> Enum.map(fn page -> %{page | description: render(page.description)} end)
  end

  def guide_page_paths, do: @guide_pages |> Map.keys() |> Enum.sort()

  def guide_page(path), do: Map.get(@guide_pages, path)

  # The short name of any authored guide, for breadcrumbs: its heading up to
  # the first colon ("Tuist Runners" for "# Tuist Runners: managed …").
  # Covers landing pages such as `/runners` that parent decision guides
  # without being one themselves.
  def short_title(path) do
    case Map.fetch(@guides, path) do
      {:ok, "# " <> markdown} -> markdown |> String.split("\n", parts: 2) |> hd() |> String.split(": ") |> hd()
      _ -> nil
    end
  end

  def get(path) do
    case Map.fetch(@pages, path) do
      {:ok, markdown} ->
        markdown = markdown <> catalog(path)

        markdown =
          if path == "/pricing", do: String.replace(markdown, "{{pricing_tables}}", pricing_tables()), else: markdown

        render(markdown)

      :error ->
        nil
    end
  end

  def source(path), do: render(Map.get(@policies, path))

  defp pricing_tables do
    Gettext.with_locale(TuistWeb.Gettext, "en", fn ->
      features = MarketingHTML.pricing_metered_features()

      feature_rows =
        Enum.map_join(features, "\n", fn feature ->
          cells = Enum.map_join(feature.values, " | ", &pricing_value/1)
          "| #{feature.name} | #{cells} |"
        end)

      notes =
        features
        |> Enum.filter(&Map.has_key?(&1, :hint_text))
        |> Enum.map_join("\n", &"- **#{&1.name}**: #{&1.description} #{&1.hint_text}")

      compute_rows =
        Enum.map_join(MarketingHTML.pricing_compute_platforms(), "\n", fn platform ->
          Enum.map_join(platform.machines, "\n", fn machine ->
            "| #{platform.name} (#{platform.description}) | #{machine.vcpus} | #{machine.memory_gb} GB | #{machine.price} |"
          end)
        end)

      terms = Enum.map_join(MarketingHTML.pricing_runner_terms(), "\n", &"- **#{&1.title}**: #{&1.description}")

      """
      ### Feature usage

      Allowances are shared across the account's caches each billing period. M means million. Pro prices below apply above the included allowance; Enterprise pricing is custom.

      | Feature | Air allowance | Pro allowance and overage | Enterprise |
      | --- | --- | --- | --- |
      #{feature_rows}

      #{notes}

      ### Compute rates (USD per minute)

      Linux runners and remote execution share these rates for equivalent CPU and memory. macOS rates apply to runners only.

      | Platform | vCPU | Memory | USD per minute |
      | --- | --- | --- | --- |
      #{compute_rows}

      #{terms}
      """
    end)
  end

  defp pricing_value(%{value: value, description: description}), do: "#{value}; #{description}"
  defp pricing_value(value) when is_binary(value), do: value

  defp render(nil), do: nil

  defp render(markdown) do
    Regex.replace(~r/\]\((\/[^\s)]*)\)/, markdown, fn _match, target ->
      "](" <> Tuist.Environment.app_url(path: target) <> ")"
    end)
  end

  defp catalog(path) do
    entries =
      case path do
        "/blog" ->
          Blog.current_posts()
          |> Enum.sort_by(& &1.date, {:desc, DateTime})
          |> Enum.take(@catalog_limit)
          |> Enum.map(&{&1.title, &1.slug})

        "/changelog" ->
          Changelog.get_entries()
          |> Enum.sort_by(& &1.date, {:desc, DateTime})
          |> Enum.take(@catalog_limit)
          |> Enum.map(&{&1.title, "/changelog/#{&1.id}"})

        "/customers" ->
          "en"
          |> Customers.get_case_studies()
          |> Enum.take(@catalog_limit)
          |> Enum.map(&{&1.title, Customers.case_study_href(&1)})

        "/newsletter" ->
          Newsletter.issues()
          |> Enum.sort_by(& &1.number, :desc)
          |> Enum.take(@catalog_limit)
          |> Enum.map(&{&1.title, "/newsletter/issues/#{&1.number}"})

        _ ->
          []
      end

    if entries == [] do
      ""
    else
      links = Enum.map_join(entries, "\n", fn {title, href} -> "- [#{escape_title(title)}](#{href})" end)

      "\n## Current entries\n\n" <>
        "Up to #{@catalog_limit} recent entries. Request individual Tuist article URLs with `Accept: text/markdown` for their full content. See the [sitemap](/sitemap.xml) for further discovery. External stories use the publisher's representation.\n\n" <>
        links <> "\n"
    end
  end

  defp escape_title(title) do
    title
    |> String.replace(~r/[\r\n]+/, " ")
    |> String.replace(~r/[\\\[\]]/, fn character -> "\\" <> character end)
  end

  def alternate_path(path) do
    path = path |> URI.parse() |> Map.fetch!(:path)

    if Map.has_key?(@pages, path) do
      "/marketing-markdown" <> if(path == "/", do: "", else: path)
    end
  end
end
