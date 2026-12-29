defmodule Tuist.Apple do
  @moduledoc false
  @external_resource "priv/apple.json"
  @devices "priv/apple.json"
           |> File.read!()
           |> JSON.decode!()
  def devices do
    @devices
  end
end
