defmodule Atlas.Engineering.Errors.DropAlerterTest do
  # credo:disable-for-next-line Credo.Check.Warning.AsyncTests
  use Atlas.DataCase, async: false
  use Mimic

  alias Atlas.Engineering.Errors
  alias Atlas.Engineering.Errors.Availability
  alias Atlas.Engineering.Errors.DropAlerter
  alias Atlas.Engineering.Errors.Event
  alias Atlas.Engineering.Projects.Project
  alias Atlas.Ingestion.Buffer
  alias Atlas.IngestRepo
  alias Atlas.Slack.API

  setup :verify_on_exit!

  setup context do
    pid = start_supervised!(DropAlerter)

    Mimic.allow(API, self(), pid)

    previous_channel = Application.get_env(:atlas, :default_alert_slack_channel)
    on_exit(fn -> Application.put_env(:atlas, :default_alert_slack_channel, previous_channel) end)

    {:ok, Map.merge(context, %{alerter: DropAlerter, pid: pid})}
  end

  describe "coalescing" do
    test "reports buffer and envelope failures without forwarding customer data", %{pid: pid} do
      Application.delete_env(:atlas, :default_alert_slack_channel)
      stub(IngestRepo, :query!, fn _, _, _ -> raise "private payload" end)
      {:ok, state} = Buffer.init(name: Event.Buffer, insert_sql: "", insert_opts: [], header: "", buffer: ["row"])
      {:reply, :ok, _} = Buffer.handle_call(:flush, nil, state)

      project = %Project{id: Ecto.UUID.generate()}
      envelope = ~s({}\n{"type":"event"}\n{}\n)
      stub(Availability, :enabled?, fn -> false end)
      :ok = Errors.ingest_envelope(project, envelope)
      stub(Availability, :enabled?, fn -> true end)
      expect(Event.Buffer, :insert, fn _ -> raise "private payload" end)
      :ok = Errors.ingest_envelope(project, envelope)

      buckets = :sys.get_state(pid).buckets
      assert buckets.flush_failure.count == 1
      assert buckets.flush_failure.byte_size == 3
      assert buckets.ingest_failure.count == 1
      refute inspect(buckets) =~ "private payload"
    end

    test "Slack reports lost counter updates separately from dropped events" do
      Application.put_env(:atlas, :default_alert_slack_channel, "C_TEST_CHANNEL")
      parent = self()

      expect(API, :post_message, 2, fn _, _, text, _ ->
        send(parent, {:posted, text})
        {:ok, %{}}
      end)

      DropAlerter.report_counter_failure(:issue_failure, 2)
      DropAlerter.report_counter_failure(:issue_account_failure, 3)
      DropAlerter.report_counter_failure(:issue_failure, 5)
      :ok = DropAlerter.flush()

      messages =
        for _ <- 1..2 do
          assert_receive {:posted, text}
          text
        end

      assert Enum.any?(messages, &String.contains?(&1, "7 issue counter updates"))
      assert Enum.any?(messages, &String.contains?(&1, "3 account attribution counter updates"))
    end

    test "Slack reports dropped buffer events apart from held flush failures" do
      Application.put_env(:atlas, :default_alert_slack_channel, "C_TEST_CHANNEL")
      parent = self()

      expect(API, :post_message, 2, fn _, _, text, _ ->
        send(parent, {:posted, text})
        {:ok, %{}}
      end)

      DropAlerter.report_flush_failure(Event.Buffer, 100, %DBConnection.ConnectionError{}, :timer.minutes(6))
      DropAlerter.report_buffer_drop(Event.Buffer, 1, 10, :buffer_full)
      DropAlerter.report_buffer_drop(Event.Buffer, 3, 30, :shutdown)
      :ok = DropAlerter.flush()

      assert_receive {:posted, first}
      assert_receive {:posted, second}
      [held, dropped] = Enum.sort_by([first, second], &String.contains?(&1, "dropped"))
      assert held =~ "holding events for retry"
      assert dropped =~ "4 event(s) dropped"
    end

    test "pages for held flush failures only once flushes have failed for five minutes" do
      Application.put_env(:atlas, :default_alert_slack_channel, "C_TEST_CHANNEL")
      parent = self()

      expect(API, :post_message, fn _, _, text, _ ->
        send(parent, {:posted, text})
        {:ok, %{}}
      end)

      # A ClickHouse move during a node roll: retries fail for under five minutes.
      DropAlerter.report_flush_failure(Event.Buffer, 100, %DBConnection.ConnectionError{}, 0)
      DropAlerter.report_flush_failure(Event.Buffer, 100, %DBConnection.ConnectionError{}, :timer.seconds(299))
      :ok = DropAlerter.flush()
      refute_received {:posted, _}

      # The same outage still failing a window later, now past five minutes.
      DropAlerter.report_flush_failure(Event.Buffer, 100, %DBConnection.ConnectionError{}, :timer.seconds(300))
      DropAlerter.report_flush_failure(Event.Buffer, 100, %DBConnection.ConnectionError{}, 0)
      :ok = DropAlerter.flush()
      assert_received {:posted, text}
      assert text =~ "2 failed flush attempt(s)"
    end

    test "coalesces repeated flush failures into a single Slack post",
         %{pid: pid} = ctx do
      test_pid = self()

      expect(API, :post_message, fn _app_key, channel, text, blocks ->
        send(test_pid, {:posted, %{channel: channel, text: text, blocks: blocks}})
        {:ok, %{}}
      end)

      Application.put_env(:atlas, :default_alert_slack_channel, "C_TEST_CHANNEL")

      Enum.each(1..25, fn _ ->
        GenServer.cast(
          pid,
          {:report, :flush_failure,
           %{
             name: "Atlas.Engineering.Errors.Event.Buffer",
             byte_size: 1_024,
             sample: "Ch.Error 81"
           }}
        )
      end)

      _ = :sys.get_state(pid)
      :ok = DropAlerter.flush(ctx.alerter)

      assert_receive {:posted, payload}, 1_000
      assert payload.text =~ "ATLAS INGEST BROKEN" or payload.text =~ "INGEST BROKEN"
      assert payload.text =~ "25"
      assert payload.text =~ "Atlas.Engineering.Errors.Event.Buffer"
      assert payload.channel == "C_TEST_CHANNEL"

      refute_receive {:posted, _}, 100
    end

    test "resets the bucket after flushing", %{pid: pid} = ctx do
      test_pid = self()

      expect(API, :post_message, 2, fn _app_key, channel, text, blocks ->
        send(test_pid, {:posted, %{channel: channel, text: text, blocks: blocks}})
        {:ok, %{}}
      end)

      Application.put_env(:atlas, :default_alert_slack_channel, "C_TEST_CHANNEL")

      GenServer.cast(pid, {:report, :ingest_failure, %{sample: "%Postgrex.Error{...}"}})
      _ = :sys.get_state(pid)
      :ok = DropAlerter.flush(ctx.alerter)

      assert_receive {:posted, payload1}, 1_000
      assert payload1.text =~ "INGEST BROKEN"

      GenServer.cast(pid, {:report, :ingest_failure, %{sample: "different"}})
      _ = :sys.get_state(pid)
      :ok = DropAlerter.flush(ctx.alerter)

      assert_receive {:posted, payload2}, 1_000
      assert payload2.text =~ "INGEST BROKEN"
    end
  end

  describe "fallbacks" do
    test "falls back to a Logger.warning on :atlas_alerts when no channel is configured",
         %{pid: pid} = ctx do
      Application.delete_env(:atlas, :default_alert_slack_channel)

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          GenServer.cast(
            pid,
            {:report, :flush_failure, %{name: "X.Buffer", byte_size: 512, sample: "boom"}}
          )

          _ = :sys.get_state(pid)
          :ok = DropAlerter.flush(ctx.alerter)
        end)

      assert log =~ "INGEST BROKEN"
      assert log =~ "no_channel_configured"
    end

    test "falls back to Logger.warning when Slack post itself fails",
         %{pid: pid} = ctx do
      Application.put_env(:atlas, :default_alert_slack_channel, "C_TEST_CHANNEL")

      expect(API, :post_message, fn _app_key, _channel, _text, _blocks ->
        {:error, :slack_api_error}
      end)

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          GenServer.cast(
            pid,
            {:report, :flush_failure, %{name: "X.Buffer", byte_size: 512, sample: "boom"}}
          )

          _ = :sys.get_state(pid)
          :ok = DropAlerter.flush(ctx.alerter)
        end)

      assert log =~ "INGEST BROKEN"
      assert log =~ ":slack_api_error"
    end
  end

  describe "telemetry" do
    test "emits [:atlas, :engineering, :errors, :ingest, :dropped] on each flush",
         %{pid: pid} = ctx do
      Application.delete_env(:atlas, :default_alert_slack_channel)
      handler_id = "test-handler-#{System.unique_integer([:positive])}"
      test_pid = self()

      :telemetry.attach(
        handler_id,
        [:atlas, :engineering, :errors, :ingest, :dropped],
        fn _event, measurements, meta, _ ->
          send(test_pid, {:telemetry, measurements, meta})
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler_id) end)

      GenServer.cast(
        pid,
        {:report, :flush_failure, %{name: "X.Buffer", byte_size: 100, sample: "s"}}
      )

      GenServer.cast(
        pid,
        {:report, :flush_failure, %{name: "X.Buffer", byte_size: 100, sample: "s"}}
      )

      _ = :sys.get_state(pid)
      :ok = DropAlerter.flush(ctx.alerter)

      assert_receive {:telemetry, %{count: 2}, %{reason: :flush_failure}}, 1_000
    end
  end
end
