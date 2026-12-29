defmodule Tuist.Marketing.ContentTest do
  use ExUnit.Case, async: true

  alias Tuist.Marketing.Blog
  alias Tuist.Marketing.Changelog

  test "local images in blog posts and changelog entries ship with the server" do
    static = Application.app_dir(:tuist, "priv/static")

    for entry <- Blog.get_posts() ++ Changelog.get_entries(),
        src <- entry.body |> Floki.parse_fragment!() |> Floki.attribute("img", "src"),
        String.starts_with?(src, "/") do
      path = src |> URI.parse() |> Map.fetch!(:path) |> URI.decode()
      assert File.regular?(Path.join(static, path)), "#{entry.title} references missing image #{src}"
    end
  end
end
