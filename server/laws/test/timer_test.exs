defmodule Tuist.TimerLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  alias Condukt.Sandbox
  alias Condukt.Sandbox.Lease
  alias TuistCommon.Ingestion.Buffer

  laws "timer ownership" do
    cutoff(&:erlang.start_timer/3)
    cutoff(&Lease.call/2)
    cutoff(&Sandbox.supports?/3)
    cutoff(&Sandbox.activity/2)
    cutoff(&Sandbox.shutdown/1)
    cutoff(&Buffer.do_flush/1)
    cutoff(&Buffer.log_deferred_flush/2)

    def reactivate do
      holder = self()
      release = Process.send_after(holder, :expired, 1)
      lease = %{held: true, holders: %{}, release: release, renew: make_ref()}

      {:noreply, %{held: true, release: nil, holders: %{^holder => monitor}, renew: renew}} =
        Lease.handle_cast({:active, holder}, lease)

      is_reference(monitor) and renew == lease.renew
    end

    law(reactivation_keeps_lease,
      ensures: reactivate(),
      proof: ~LEAN"""
      lynx_check (depth := 16)
      """
    )

    def stale_timeouts do
      old = make_ref()
      lease = %{held: true, holders: %{}, release: make_ref(), renew: make_ref()}
      lazy = %{timer: make_ref(), sandbox: %Sandbox{}, idle: false}
      buffer = %{timer: make_ref(), buffer: ["row"], buffer_size: 3}

      Lease.handle_info({:timeout, old, :release}, lease) == {:noreply, lease} and
        Lease.handle_info({:timeout, old, :renew}, lease) == {:noreply, lease} and
        Sandbox.Lazy.Server.handle_info({:timeout, old, :idle}, lazy) == {:noreply, lazy} and
        Buffer.handle_info({:timeout, old, :tick}, buffer) == {:noreply, buffer}
    end

    law(stale_timeouts_do_nothing,
      ensures: stale_timeouts(),
      proof: ~LEAN"""
      lynx_check (depth := 16)
      """
    )
  end
end
