defmodule Atlas.Labels.RendererTest do
  use ExUnit.Case, async: true

  alias Atlas.Labels.Renderer

  test "text rendering recovers from a native abort or segmentation fault" do
    Mimic.stub(MuonTrap, :cmd, &Mimic.call_original(MuonTrap, :cmd, [&1, &2, &3]))

    for status <- [134, 139] do
      Mimic.expect(MuonTrap, :cmd, fn "vips", ["--vips-concurrency=1", "text" | _], _ ->
        {"native crash", status}
      end)

      assert {"R02-11 & UPLINK", png} = Renderer.render(%{"text" => "R02-11 & UPLINK"}, 38.1, 10)
      assert <<137, 80, 78, 71, 13, 10, 26, 10, 13::32, "IHDR", 305::32, 80::32, _::binary>> = png
    end
  end

  test "a repeated native crash remains an error" do
    Mimic.stub(MuonTrap, :cmd, &Mimic.call_original(MuonTrap, :cmd, [&1, &2, &3]))

    for status <- [134, 139] do
      Mimic.expect(MuonTrap, :cmd, 2, fn _, _, _ -> {"native crash", status} end)

      assert catch_throw(Renderer.render(%{"text" => "R02-11"}, 38.1, 10)) ==
               {:api, 400, "Label image could not be rendered."}
    end
  end

  test "ordinary rendering errors are not retried" do
    Mimic.stub(MuonTrap, :cmd, &Mimic.call_original(MuonTrap, :cmd, [&1, &2, &3]))
    Mimic.expect(MuonTrap, :cmd, fn _, _, _ -> {"rendering error", 1} end)

    assert catch_throw(Renderer.render(%{"text" => "R02-11"}, 38.1, 10)) ==
             {:api, 400, "Label image could not be rendered."}
  end
end
