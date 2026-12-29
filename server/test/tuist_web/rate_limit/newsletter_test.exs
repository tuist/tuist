defmodule TuistWeb.RateLimit.NewsletterTest do
  use ExUnit.Case, async: true

  alias TuistWeb.RateLimit.Newsletter

  test "gives each requester address its own budget" do
    unique = System.unique_integer([:positive])
    network = {10, unique |> div(256) |> rem(256), rem(unique, 256)}

    requester = fn host ->
      %{Plug.Test.conn(:post, "/newsletter") | remote_ip: Tuple.insert_at(network, 3, host)}
    end

    for _ <- 1..10, do: assert({:allow, _} = Newsletter.hit_requester(requester.(1)))
    assert {:deny, _} = Newsletter.hit_requester(requester.(1))
    assert {:allow, _} = Newsletter.hit_requester(requester.(2))
  end

  test "allows three emails to one recipient, however the address is written" do
    name = "reader-#{System.unique_integer([:positive])}"

    assert {:allow, _} = Newsletter.hit_recipient("#{name}@example.com")
    assert {:allow, _} = Newsletter.hit_recipient(" #{String.upcase(name)}@Example.com ")
    assert {:allow, _} = Newsletter.hit_recipient("#{name}@example.com")
    assert {:deny, _} = Newsletter.hit_recipient("#{name}@example.com")

    assert {:allow, _} = Newsletter.hit_recipient("other-#{name}@example.com")
  end
end
