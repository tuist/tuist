defmodule Atlas.BrowserTest do
  use ExUnit.Case, async: true

  alias Atlas.Browser

  @tag :tmp_dir
  test "the Chrome wrapper passes Atlas's proxy flags before BrowseChrome's arguments", %{tmp_dir: tmp_dir} do
    # A path with a space and a quote must reach exec as one word.
    chrome = Path.join(tmp_dir, "chrome it's")
    File.write!(chrome, ~s(#!/bin/sh\nfor arg in "$@"; do echo "$arg"; done\n))
    File.chmod!(chrome, 0o755)

    wrapper = Browser.proxied_chrome!(chrome, 41_234)
    {output, 0} = System.cmd(wrapper, ["--headless=new", "about:blank"])

    assert String.split(output, "\n", trim: true) == [
             "--proxy-server=http://127.0.0.1:41234",
             "--proxy-bypass-list=<-loopback>",
             "--force-webrtc-ip-handling-policy=disable_non_proxied_udp",
             "--disable-quic",
             "--headless=new",
             "about:blank"
           ]
  end
end
