defmodule Tuist.Sandboxes.NodePresence do
  @moduledoc """
  Cluster-wide presence of connected sandboxd nodes. Each
  `TuistWeb.SandboxNodeWebSock` tracks itself under its node name on the
  `"sandbox_nodes"` topic, so every web replica sees every node
  regardless of which replica holds the socket.

  This is a bare `Phoenix.Tracker`, not a `Phoenix.Presence`: nothing
  subscribes to presence diffs, and `Phoenix.Presence` computes each diff
  in a task linked to the tracker shard whose failure it does not handle.
  A task that waits more than 5 s for the shard's start handshake (as when
  the replica stalls) exits with `:timeout`, and the shard crashed on its
  `:DOWN`, taking every node socket on the replica with it (2026-11-10,
  2026-11-12 and 2026-12-03). `handle_diff/2` therefore does nothing.

  Another replica sees a node's report only once the tracker gossips it,
  which it does once per `broadcast_period`. Admission waits on that
  report: a resume that grows a node's carve-out waits for the daemon to
  report the new limit, and on any replica but the socket's a 1.5 s
  period (Phoenix's default) was most of a resume's admission time.
  Reports are rare (one every 30 s, or on a change), so a short period
  adds little traffic.

  A replica learns about the others from their heartbeats, and an idle
  tracker only sends one every `max_silent_periods` broadcast periods, so
  a replica that has just started could take that long to see any node.
  Heartbeating every 3 s keeps that gap short; `down_period` stays at the
  default 30 s so a replica is not dropped for a short stall.
  """
  use Phoenix.Tracker

  def start_link(_opts) do
    Phoenix.Tracker.start_link(__MODULE__, nil,
      name: __MODULE__,
      pubsub_server: Tuist.PubSub,
      broadcast_period: 200,
      max_silent_periods: 15,
      down_period: 30_000
    )
  end

  @impl Phoenix.Tracker
  def init(nil), do: {:ok, nil}

  @impl Phoenix.Tracker
  def handle_diff(_diff, state), do: {:ok, state}
end
