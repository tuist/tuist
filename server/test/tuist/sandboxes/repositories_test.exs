defmodule Tuist.Sandboxes.RepositoriesTest do
  use ExUnit.Case, async: true

  alias Tuist.Sandboxes.Repositories

  test "normalize keeps github.com repositories as owner/name and other hosts as host/path" do
    for {input, expected} <- [
          {"acme/app", "acme/app"},
          {"https://github.com/acme/app.git", "acme/app"},
          {"git@github.com:acme/app.git", "acme/app"},
          {"github.com/acme/app", "acme/app"},
          {"https://gitlab.com/acme/mobile/ios/app", "gitlab.com/acme/mobile/ios/app"},
          {"git@gitlab.com:acme/mobile/ios/app.git", "gitlab.com/acme/mobile/ios/app"},
          # An SSH port is not part of the instance; an HTTPS port is.
          {"ssh://git@gitlab.example.com:2222/ios/app.git", "gitlab.example.com/ios/app"},
          {"https://gitlab.example.com:8443/ios/app/", "gitlab.example.com:8443/ios/app"},
          {"https://oauth2:secret@gitlab.example.com/ios/app.git", "gitlab.example.com/ios/app"},
          {" gitlab.example.com/ios/app\n", "gitlab.example.com/ios/app"}
        ] do
      assert Repositories.normalize(input) == expected, "#{inspect(input)}"
    end
  end

  test "normalize refuses what names no repository" do
    for input <- ["acme", "gitlab.com/group", "acme/app; rm -rf /", "gitlab.com/../etc/passwd", "", nil, 42] do
      assert is_nil(Repositories.normalize(input)), "#{inspect(input)}"
    end
  end
end
