defmodule TuistWeb.Helpers.TranslatedHTML do
  @moduledoc """
  Renders translations that carry markup.

  Translations are generated and reach main without review, so their text is
  never trusted as HTML. Use this instead of passing a translation to `raw/1`.
  """

  import Phoenix.HTML, only: [html_escape: 1, raw: 1, safe_to_string: 1]

  @doc """
  Escapes a translation, keeping only plain `<strong>` tags, and fills in its
  bindings. Bindings are escaped too, unless they are safe HTML.

      translated_html(&dgettext("marketing", "Built at %{company}.", &1), company: raw(link))
  """
  def translated_html(translate, bindings) when is_function(translate, 1) do
    # Bind every name to its own placeholder, so the translation's text can be
    # escaped before any trusted HTML is in it.
    template = translate.(Enum.map(bindings, fn {name, _value} -> {name, "%{#{name}}"} end))
    values = Map.new(bindings, fn {name, value} -> {"%{#{name}}", escape(value)} end)

    template
    |> escape()
    |> String.replace("&lt;strong&gt;", "<strong>")
    |> String.replace("&lt;/strong&gt;", "</strong>")
    |> String.replace(Map.keys(values), &Map.fetch!(values, &1))
    |> raw()
  end

  defp escape(value), do: value |> html_escape() |> safe_to_string()
end
