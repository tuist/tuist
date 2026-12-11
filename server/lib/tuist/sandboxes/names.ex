defmodule Tuist.Sandboxes.Names do
  @moduledoc """
  Readable names for sandboxes whose creator chose none, such as
  `brisk-otter`, so `ssh <name>@tuist.run` and `tuist sandbox list --name`
  work without copying an id.

  A name is unique among the account's sandboxes that are not deleted, so
  `generate/1` tries a few random pairs (about 7,500 of them) and, when an
  account holds many, adds a number. Two creates that draw the same name at
  once are told by the unique index, as with a chosen name.
  """
  alias Tuist.Sandboxes

  @adjectives ~w(
    amber ample apt balmy bold brave breezy bright brisk calm candid cheery civil
    clever cosmic cozy crisp curly dapper deft eager early easy fancy fleet fluffy
    fond frank fresh gentle giddy glad golden grand happy hardy hazy honest humble
    jolly keen kind lively lucid lucky mellow merry mighty misty modest neat nimble
    noble odd plucky polite proud quick quiet rapid ready rosy rustic shiny silky
    silver sleek smooth snappy snug social spry steady stellar sturdy sunny super
    swift tidy tiny trusty upbeat urban vivid warm wavy wise witty young zany zesty
  )

  @nouns ~w(
    acorn badger beacon birch bison canyon cedar comet coral cricket dingo dolphin
    ember falcon fern finch fjord gecko glacier harbor hazel heron ibis iris jackal
    kayak kestrel koala lagoon lantern lemur lily lynx magpie maple marmot meadow
    meteor mole moose narwhal nebula newt oasis ocelot orchid osprey otter owl panda
    pebble pelican pine plover puffin quail quartz raven reef robin sable salmon
    sequoia sparrow spruce stork summit swan tapir tern thistle tiger topaz toucan
    tulip turtle valley walrus willow wombat wren yak zebra
  )

  @attempts 5

  @doc "A name no sandbox of `account` holds right now."
  def generate(account), do: generate(account, @attempts)

  defp generate(account, attempts_left) do
    name = if attempts_left > 0, do: candidate(), else: "#{candidate()}-#{Enum.random(10..9999)}"
    unless_taken(name, account) || generate(account, attempts_left - 1)
  end

  defp candidate, do: "#{Enum.random(@adjectives)}-#{Enum.random(@nouns)}"

  defp unless_taken(name, account) do
    if Sandboxes.list_sandboxes(account, name: name, limit: 1) == [], do: name
  end
end
