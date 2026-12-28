defmodule TuistWeb.Helpers.TranslatedHTMLTest do
  use ExUnit.Case, async: true
  use Gettext, backend: TuistWeb.Gettext

  import Phoenix.HTML, only: [raw: 1, safe_to_string: 1]

  alias TuistWeb.Helpers.TranslatedHTML

  # Stands in for a Gettext lookup whose translation is `text`.
  defp render(text, bindings) do
    fn placeholders -> Enum.reduce(placeholders, text, fn {k, v}, acc -> String.replace(acc, "%{#{k}}", v) end) end
    |> TranslatedHTML.translated_html(bindings)
    |> safe_to_string()
  end

  test "fills in a real Gettext message with safe HTML" do
    html =
      TranslatedHTML.translated_html(
        &dgettext("marketing", "Explore the %{companion_apps} for macOS and iOS.", &1),
        companion_apps: raw(~s(<a href="/download">apps</a>))
      )

    assert safe_to_string(html) == ~s(Explore the <a href="/download">apps</a> for macOS and iOS.)
  end

  test "a translation cannot add elements or attributes" do
    for payload <- [
          "<script src=//cdn.jsdelivr.net/npm/x></script>",
          "<img src=x onerror=alert(1)>",
          "<strong onclick=alert(1)>",
          ~s(<a href="//example.com">)
        ] do
      html = render("Hola %{link}" <> payload, link: raw("<b>ok</b>"))

      assert html =~ "Hola <b>ok</b>&lt;"
      assert html |> Floki.parse_fragment!() |> Floki.find("script, img, strong, a") == []
    end
  end

  test "keeps plain strong tags and escapes bindings that are not safe HTML" do
    assert render("De <strong>%{branch}</strong>", branch: "<i>&main") == "De <strong>&lt;i&gt;&amp;main</strong>"
  end

  test "a binding's value is never expanded or unescaped again" do
    assert render("%{message} en %{link}", message: "%{link} <strong>", link: raw("<a>l</a>")) ==
             "%{link} &lt;strong&gt; en <a>l</a>"
  end
end
