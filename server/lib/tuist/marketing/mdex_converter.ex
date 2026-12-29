defmodule Tuist.Marketing.MDExConverter do
  @moduledoc """
  Compile-time MDEx helper for marketing blog content.

  It converts markdown to HTML for all existing consumers and can also
  precompile selected posts into a HEEx template that is rendered later with
  runtime assigns from LiveView.
  """

  use Noora

  alias Phoenix.HTML.Safe
  alias Tuist.Markdown

  @copy_icon %{__changed__: nil} |> Noora.Icon.copy() |> Safe.to_iodata() |> IO.iodata_to_binary()
  @copy_check_icon %{__changed__: nil} |> Noora.Icon.check() |> Safe.to_iodata() |> IO.iodata_to_binary()

  @mdex_options [
    extension: [
      strikethrough: true,
      table: true,
      autolink: true,
      tasklist: true,
      math_dollars: true,
      header_id_prefix: "",
      phoenix_heex: true,
      alerts: true
    ],
    parse: [
      smart: false,
      relaxed_autolinks: true
    ],
    render: [
      unsafe: true
    ],
    syntax_highlight: [
      # CSS classes, colored with Noora tokens by assets/shared/css/syntax.css.
      formatter: :html_linked
    ]
  ]

  def convert(_path, body, _attrs, _opts), do: body

  def compile_markdown(markdown, path, live?) do
    document = build_document(markdown, path)
    html = MDEx.to_html!(document)

    template =
      if live? do
        compile_heex_template(html, path)
      end

    {html, template}
  end

  defp build_document(markdown, path) do
    [markdown: markdown]
    |> Keyword.merge(@mdex_options)
    |> MDEx.new()
    |> MDExKatex.attach(
      katex_init: "",
      katex_block_attrs: &katex_block_attrs/1,
      katex_inline_attrs: &katex_inline_attrs/1
    )
    |> MDEx.Document.append_steps(
      wrap_tables: &wrap_tables(&1, path),
      wrap_code_blocks: &wrap_code_blocks/1
    )
  end

  defp wrap_tables(document, path) do
    {document, _index} =
      MDEx.traverse_and_update(document, 0, fn
        %MDEx.Table{} = table, index ->
          html = MDEx.to_html!(%MDEx.Document{nodes: [table]}, @mdex_options)
          id = "marketing-markdown-table-#{:erlang.phash2(path)}-#{index}"

          block = %MDEx.HtmlBlock{
            literal: """
            <div id="#{id}" class="noora-table" phx-hook="NooraTable" phx-no-curly-interpolation>
              <div data-part="scroll-container">#{html}</div>
              <div data-part="scrollbar" aria-hidden="true"><div data-part="scrollbar-content"></div></div>
              <div data-part="overlay-scrollbar" aria-hidden="true"><div data-part="overlay-thumb"></div></div>
            </div>
            """
          }

          {block, index + 1}

        node, index ->
          {node, index}
      end)

    document
  end

  defp katex_block_attrs(sequence) do
    ~s(id="katex-#{sequence}" class="katex-block" phx-hook="KaTeX" phx-update="ignore")
  end

  defp katex_inline_attrs(sequence) do
    ~s(id="katex-inline-#{sequence}" class="katex-inline" phx-hook="KaTeX" phx-update="ignore")
  end

  defp compile_heex_template(html, path) do
    env = __ENV__

    Phoenix.LiveView.TagEngine.compile(
      html,
      file: path,
      line: 1,
      caller: env,
      indentation: 0,
      tag_handler: Phoenix.LiveView.HTMLEngine
    )
  end

  defp wrap_code_blocks(document) do
    MDEx.traverse_and_update(document, fn
      %MDEx.CodeBlock{info: info, literal: literal} ->
        language = info |> String.split(~r/\s/, parts: 2) |> List.first() || ""

        if language == "mermaid" do
          mermaid_block(literal)
        else
          code_window(info, literal, language)
        end

      %MDEx.Alert{} = alert ->
        alert_block(alert)

      node ->
        node
    end)
  end

  defp alert_block(%MDEx.Alert{alert_type: alert_type, title: custom_title, nodes: nodes}) do
    {status, default_title} = alert_meta(alert_type)
    title = if custom_title in [nil, ""], do: default_title, else: custom_title
    body = MDEx.to_html!(%MDEx.Document{nodes: nodes}, @mdex_options)

    assigns = %{
      __changed__: nil,
      id: nil,
      type: "primary",
      status: status,
      size: "large",
      dismissible: false,
      show_icon: true,
      title: title,
      description: nil,
      action: [],
      rest: %{},
      inner_block: [
        %{__slot__: :inner_block, inner_block: fn _changed, _arg -> Phoenix.HTML.raw(body) end}
      ]
    }

    html =
      assigns
      |> Noora.Alert.alert()
      |> Safe.to_iodata()
      |> IO.iodata_to_binary()
      |> String.replace(~r/<!--.*?-->/s, "")

    %MDEx.HtmlBlock{literal: html}
  end

  defp alert_meta(:note), do: {"information", "Note"}
  defp alert_meta(:tip), do: {"success", "Tip"}
  defp alert_meta(:important), do: {"information", "Important"}
  defp alert_meta(:warning), do: {"warning", "Warning"}
  defp alert_meta(:caution), do: {"error", "Caution"}
  defp alert_meta(_), do: {"information", "Note"}

  defp mermaid_block(literal) do
    diagram = literal |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()
    id = "mermaid-" <> Integer.to_string(:erlang.phash2(literal))

    %MDEx.HtmlBlock{
      literal:
        ~s(<div id="#{id}" phx-update="ignore" phx-no-curly-interpolation><pre class="mermaid">#{diagram}</pre></div>)
    }
  end

  defp code_window(info, literal, language) do
    highlighted_html =
      "```#{info}\n#{literal}```"
      |> MDEx.to_html!(@mdex_options)
      |> close_tokens_before_line_breaks()
      |> protect_highlight_whitespace()

    copy_source = literal |> String.trim() |> Markdown.html_escape()

    # Live posts compile to HEEx, where `{` starts an interpolation, so code
    # (JSON, Elixir, Swift...) must opt out or the post fails to compile.
    %MDEx.HtmlBlock{
      literal: """
      <div class="code-window" phx-no-curly-interpolation>\
      <div data-part="bar">\
      <div data-part="language">#{language}</div>\
      <div data-part="copy" class="noora-ghost-button" data-variant="secondary" data-size="large"><span data-part="copy-icon">#{@copy_icon}</span><span data-part="copy-check-icon">#{@copy_check_icon}</span></div>\
      </div>\
      <template data-part="copy-source">#{copy_source}</template>\
      <div data-part="code">#{highlighted_html}</div>\
      </div>
      """
    }
  end

  # The highlighter can carry a token across lines (a Rust `///` doc comment,
  # a shell line continuation, or a diff hunk, for example), so its `<span>`
  # opens in one line's wrapper and closes in a later one. Browsers tolerate
  # it, but HEEx rejects the markup in live posts. At each line break, close
  # the spans still open and reopen them in the next line, so every line's
  # markup is balanced and keeps its token classes.
  @line_break ~r/\n<\/div><div class="l-line"[^>]*>/
  @span_tag ~r/<span\b[^>]*>|<\/span>/

  defp close_tokens_before_line_breaks(html) do
    {parts, _open} =
      @line_break
      |> Regex.split(html, include_captures: true)
      |> Enum.map_reduce([], fn part, open ->
        if Regex.match?(@line_break, part) do
          reopened = open |> Enum.reverse() |> Enum.join()
          {String.duplicate("</span>", length(open)) <> part <> reopened, open}
        else
          {part, track_open_spans(part, open)}
        end
      end)

    Enum.join(parts)
  end

  defp track_open_spans(content, open) do
    @span_tag
    |> Regex.scan(content)
    |> Enum.reduce(open, fn
      ["</span>"], [_ | rest] -> rest
      ["</span>"], [] -> []
      [tag], stack -> [tag | stack]
    end)
  end

  defp protect_highlight_whitespace(html) do
    Regex.replace(~r/(?<=>)([ \t]+)(?=<)/, html, fn _match, whitespace ->
      whitespace
      |> String.graphemes()
      |> Enum.map_join(&highlight_whitespace/1)
    end)
  end

  defp highlight_whitespace(" "), do: ~s(<span data-code-whitespace="true">&nbsp;</span>)
  defp highlight_whitespace("\t"), do: ~s(<span data-code-whitespace="true">\t</span>)
end
