defmodule Atlas.Licenses.ConfigTest do
  use ExUnit.Case, async: true

  alias Atlas.Licenses.Config

  test "parses the ML-DSA-65 scope, with none as the kill switch" do
    for {value, scope} <- [
          {nil, :all},
          {"", :all},
          {"none", []},
          {" off ", []},
          {"lic-1, acct-2,", ["lic-1", "acct-2"]}
        ] do
      assert Config.mldsa65_scope(value) == scope, inspect(value)
    end
  end
end
