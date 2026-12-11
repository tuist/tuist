defmodule Atlas.URLTest do
  use ExUnit.Case, async: true

  test "rejects unique local IPv6 literals across fc00::/7" do
    for host <- ["fc00::1", "fd00:10:96::1", "fdff:ffff::1"] do
      assert {:error, message} = Atlas.URL.validate_public("http://[#{host}]/")
      assert message =~ "local or private"
    end

    assert {:ok, _uri} = Atlas.URL.validate_public("https://[2606:4700::1111]/")
  end
end
