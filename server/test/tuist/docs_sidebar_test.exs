defmodule Tuist.Docs.SidebarTest do
  use ExUnit.Case, async: true
  use Mimic

  alias Tuist.Docs
  alias Tuist.Docs.CLI
  alias Tuist.Docs.Loader
  alias Tuist.Docs.Page
  alias Tuist.Docs.Sidebar

  test "tree returns a non-empty list of groups" do
    stub(CLI, :sidebar_items, fn -> [] end)

    tree = Sidebar.tree()
    assert [_ | _] = tree
  end

  test "groups channels and calendar under Release in CLI fallback and server navigation" do
    stub(CLI, :sidebar_items, fn -> [] end)
    [cli] = Sidebar.cli_tree()
    server = Enum.find(Sidebar.guides_tree(), &(&1.label == "Server"))
    self_hosting = Enum.find(server.items, &(&1.label == "Self-hosting"))

    for {items, base} <- [{cli.items, "/en/cli"}, {self_hosting.items, "/en/guides/server/self-host"}] do
      release = Enum.find(items, &(&1.label == "Release"))
      assert is_nil(release.slug)

      assert Enum.map(release.items, &{&1.label, &1.slug}) == [
               {"Channels", "#{base}/release/channels"},
               {"Calendar", "#{base}/release/calendar"}
             ]
    end
  end

  test "every authored navigation label is available to the translation rule" do
    stub(CLI, :sidebar_items, fn -> [] end)

    catalog =
      "../../priv/docs/strings/en.json"
      |> Path.expand(__DIR__)
      |> File.read!()
      |> JSON.decode!()
      |> catalog_texts()
      |> MapSet.new()

    # Example names come from project READMEs, not the navigation catalog.
    examples = MapSet.new(Loader.load_example_items!(), &elem(&1, 0))

    missing =
      Sidebar.tree()
      |> navigation_labels()
      |> Enum.reject(&(is_nil(&1) or MapSet.member?(catalog, &1) or MapSet.member?(examples, &1)))
      |> Enum.uniq()

    assert missing == [], "Navigation labels missing from strings/en.json: #{inspect(missing)}"
  end

  test "puts install and the starting journeys first in the guides sidebar" do
    [%Sidebar.Group{label: nil, items: [install, chooser]} | rest] = Sidebar.guides_tree()

    assert install.label == "Install Tuist"
    assert install.slug == "/en/guides/install-tuist"
    assert install.icon == "download"

    assert chooser.label == "Get started"
    assert chooser.slug == "/en/guides/get-started"
    assert chooser.icon == "bulb"

    assert Enum.map(chooser.items, &{&1.label, &1.slug}) == [
             {"Xcode project", "/en/guides/get-started/existing-xcode-project"},
             {"Generated Xcode project", "/en/guides/get-started/generated-xcode-project"},
             {"Gradle project", "/en/guides/get-started/gradle-project"},
             {"Elixir project", "/en/guides/get-started/elixir-project"},
             {"Rust project", "/en/guides/get-started/rust-project"},
             {"Bazel project", "/en/guides/get-started/bazel-project"},
             {"Struo project", "/en/guides/get-started/struo-project"}
           ]

    assert Enum.find(chooser.items, &(&1.label == "Rust project")).icon == "brand_rust"

    refute Enum.any?(rest, &(&1.label == "Guides"))
    refute Enum.any?(rest, &(&1.label == "Tutorials"))
  end

  test "previews separates build systems, supported types, and ways to run" do
    bundles = Enum.find(Sidebar.guides_tree(), &(&1.label == "Bundles"))
    previews = Enum.find(bundles.items, &(&1.label == "Previews"))

    assert [build, types, run] = previews.items
    assert build.label == "Build and publish"
    assert {types.label, types.slug} == {"Supported types", "/en/guides/features/previews/types"}
    assert run.label == "Run previews"

    assert Enum.map(build.items, &{&1.label, &1.slug, &1.icon}) == [
             {"Xcode", "/en/guides/features/previews/xcode", "brand_apple"},
             {"Gradle", "/en/guides/features/previews/gradle", "brand_gradle"},
             {"Bazel", "/en/guides/features/previews/bazel", "brand_bazel"},
             {"Struo", "/en/guides/features/previews/struo", "brand_once"}
           ]

    assert Enum.map(run.items, &{&1.label, &1.slug}) == [
             {"CLI", "/en/guides/features/previews/run/cli"},
             {"macOS app", "/en/guides/features/previews/run/macos"},
             {"iPhone app", "/en/guides/features/previews/run/ios"}
           ]
  end

  test "links every Rust journey with the Rust brand logo" do
    rust_slugs =
      for group <- Sidebar.guides_tree(),
          item <- group.items,
          child <- item.items,
          child.icon == "brand_rust",
          do: child.slug

    assert MapSet.new(rust_slugs) ==
             MapSet.new([
               "/en/guides/get-started/rust-project",
               "/en/guides/features/cache/rust",
               "/en/guides/features/build-insights/rust",
               "/en/guides/features/test-insights/rust",
               "/en/guides/features/test-insights/flaky-tests/rust",
               "/en/guides/features/test-sharding/rust",
               "/en/guides/features/test-code-coverage/rust",
               "/en/guides/features/selective-testing/rust"
             ])
  end

  test "links the library documentation from the references sidebar" do
    libraries = Enum.find(Sidebar.references_tree(), &(&1.label == "Libraries"))

    assert [%{label: "Elixir", url: "https://hexdocs.pm/tuist_ex", icon: "brand_elixir"}] = libraries.items
  end

  test "all sidebar slugs correspond to actual docs pages" do
    stub(CLI, :sidebar_items, fn -> [] end)

    stub(CLI, :get_page, fn
      "/en/cli/debugging" = slug ->
        %Page{slug: slug, title: "Debugging", body: "Debugging", source_path: "test://cli/debugging"}

      "/en/cli/directories" = slug ->
        %Page{slug: slug, title: "Directories", body: "Directories", source_path: "test://cli/directories"}

      "/en/cli/shell-completions" = slug ->
        %Page{
          slug: slug,
          title: "Shell completions",
          body: "Shell completions",
          source_path: "test://cli/shell-completions"
        }

      _slug ->
        nil
    end)

    slugs = collect_slugs(Sidebar.tree())

    for slug <- slugs do
      assert Docs.get_page(slug) != nil, "Sidebar references non-existent page: #{slug}"
    end
  end

  test "item_active? returns true for matching slug" do
    item = %Sidebar.Item{label: "Test", slug: "/en/guides/install-tuist"}
    assert Sidebar.item_active?(item, "/en/guides/install-tuist")
    refute Sidebar.item_active?(item, "/en/guides/other")
  end

  test "item_or_children_active? returns true for child match" do
    item = %Sidebar.Item{
      label: "Parent",
      slug: "/en/parent",
      items: [
        %Sidebar.Item{label: "Child", slug: "/en/parent/child"}
      ]
    }

    assert Sidebar.item_or_children_active?(item, "/en/parent")
    assert Sidebar.item_or_children_active?(item, "/en/parent/child")
    refute Sidebar.item_or_children_active?(item, "/en/other")
  end

  test "localizes each Insights item by its catalogue path, not by English label" do
    tree = Sidebar.tree_for_tab(:guides, "es")

    es_strings =
      "../../priv/docs/strings/es.json"
      |> Path.expand(__DIR__)
      |> File.read!()
      |> JSON.decode!()

    insights_by_category =
      for %Sidebar.Group{category: category, items: items} <- tree,
          category in ["Builds", "Tests", "Bundles"],
          item <- items,
          item.slug in [
            "/es/guides/features/build-insights",
            "/es/guides/features/test-insights",
            "/es/guides/features/bundle-insights"
          ],
          into: %{} do
        {category, item}
      end

    assert insights_by_category |> Map.keys() |> Enum.sort() == ["Builds", "Bundles", "Tests"]

    for {_category, item} <- insights_by_category do
      expected = get_in(es_strings, String.split(item.text_path, ".") ++ ["text"])
      assert is_binary(expected)
      assert item.label == expected
    end
  end

  test "returns the top-level category for localized slugs" do
    assert Sidebar.category_for_slug("/en/guides/install-tuist") == "Guides"
    assert Sidebar.category_for_slug("/ko/guides/install-tuist") == "Guides"
    assert Sidebar.category_for_slug("/en/guides/get-started/ask") == "Guides"
    assert Sidebar.category_for_slug("/en/not-in-the-sidebar") == "Docs"
  end

  @tag :locale
  test "localized Struo navigation prefers current translations while keeping Once pages accessible" do
    paths = [
      "get-started/struo-project",
      "features/cache/struo",
      "features/build-insights/struo",
      "features/test-insights/struo",
      "features/test-insights/flaky-tests/struo",
      "features/test-sharding/struo",
      "features/runners/struo",
      "features/previews/struo"
    ]

    for locale <- ~w(ja es) do
      slugs = collect_slugs(Sidebar.tree_for_tab(:guides, locale))

      for path <- paths do
        slug = "/#{locale}/guides/#{path}"
        assert slug in slugs
        assert %{slug: ^slug} = Docs.get_page(slug)

        legacy_slug = String.replace(slug, "struo", "once")
        refute legacy_slug in slugs
        assert %{slug: ^legacy_slug} = Docs.get_page(legacy_slug)
      end
    end

    # Without either translation, keep the current name for the English fallback.
    assert "/untranslated/guides/get-started/struo-project" in collect_slugs(
             Sidebar.tree_for_tab(:guides, "untranslated")
           )
  end

  defp collect_slugs(groups) do
    Enum.flat_map(groups, fn group ->
      Enum.flat_map(group.items, &collect_item_slugs/1)
    end)
  end

  defp collect_item_slugs(%{slug: slug, items: items}) do
    own = if slug, do: [slug], else: []
    own ++ Enum.flat_map(items, &collect_item_slugs/1)
  end

  defp navigation_labels(nodes) do
    Enum.flat_map(nodes, fn node -> [node.label | navigation_labels(node.items)] end)
  end

  defp catalog_texts(map) do
    Enum.flat_map(map, fn
      {"text", value} when is_binary(value) -> [value]
      {_key, value} when is_map(value) -> catalog_texts(value)
      _ -> []
    end)
  end
end
