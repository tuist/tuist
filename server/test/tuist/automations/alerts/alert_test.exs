defmodule Tuist.Automations.Alerts.AlertTest do
  use TuistTestSupport.Cases.DataCase, async: true

  alias Tuist.Automations.Alerts.Alert
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  defp valid_attrs(project, overrides \\ %{}) do
    Map.merge(
      %{
        "project_id" => project.id,
        "name" => "Auto-quarantine flaky tests",
        "monitor_type" => "flakiness_rate",
        "trigger_config" => %{"threshold" => 10, "window_type" => "last_days", "window" => "30d"},
        "trigger_actions" => [%{"type" => "change_state", "state" => "muted"}]
      },
      overrides
    )
  end

  describe "changeset/2" do
    test "test_duration needs a statistic, a millisecond threshold and a calendar window" do
      project = ProjectsFixtures.project_fixture()
      config = %{"statistic" => "p90", "threshold" => 10_000, "window_type" => "last_days", "window" => "30d"}
      attrs = valid_attrs(project, %{"monitor_type" => "test_duration", "trigger_config" => config})

      assert Alert.changeset(%Alert{}, attrs).valid?

      for {change, error} <- [
            {%{"statistic" => "p95"}, "statistic must be one of: average, p50, p90, p99"},
            {%{"threshold" => 2.5}, "threshold must be a positive integer of milliseconds"},
            {%{"threshold" => 0}, "threshold must be a positive integer of milliseconds"},
            {%{"window_type" => "rolling", "rolling_window_size" => 50},
             "window_type must be last_days for test duration"},
            {%{"window" => "12h"}, "window must be a string like '30d' (day-level only)"}
          ] do
        changeset = Alert.changeset(%Alert{}, Map.put(attrs, "trigger_config", Map.merge(config, change)))
        assert error in errors_on(changeset).trigger_config
      end

      changeset =
        Alert.changeset(
          %Alert{},
          Map.merge(attrs, %{
            "recovery_enabled" => true,
            "recovery_config" => %{"window_type" => "last_days", "window" => "7d", "condition" => "no_new_matches"},
            "recovery_actions" => [%{"type" => "change_state", "state" => "enabled"}]
          })
        )

      assert "condition no_new_matches is not supported for test duration" in errors_on(changeset).recovery_config
    end

    test "existing-match actions are opt-in and require a boolean on a metric monitor" do
      project = ProjectsFixtures.project_fixture()
      attrs = valid_attrs(project)
      refute Alert.apply_actions_to_existing_matches?(%Alert{trigger_config: attrs["trigger_config"]})

      for value <- [true, false] do
        config = Map.put(attrs["trigger_config"], "apply_actions_to_existing_matches", value)
        assert Alert.changeset(%Alert{}, Map.put(attrs, "trigger_config", config)).valid?
      end

      config = Map.put(attrs["trigger_config"], "apply_actions_to_existing_matches", "true")
      changeset = Alert.changeset(%Alert{}, Map.put(attrs, "trigger_config", config))
      assert "apply_actions_to_existing_matches must be a boolean" in errors_on(changeset).trigger_config

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "monitor_type" => "test_updated",
            "trigger_config" => %{"events" => ["marked_flaky"], "apply_actions_to_existing_matches" => true}
          })
        )

      assert "applying actions to existing matches requires a metric monitor" in errors_on(changeset).trigger_config
    end

    test "is valid with valid attributes" do
      project = ProjectsFixtures.project_fixture()
      changeset = Alert.changeset(%Alert{}, valid_attrs(project))
      assert changeset.valid?
    end

    test "accepts state filters for trigger and recovery" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "trigger_config" => %{
              "threshold" => 10,
              "window_type" => "last_days",
              "window" => "30d",
              "states" => ["enabled", "muted"]
            },
            "recovery_enabled" => true,
            "recovery_config" => %{"window_type" => "last_days", "window" => "14d", "states" => ["muted"]},
            "recovery_actions" => [%{"type" => "change_state", "state" => "enabled"}]
          })
        )

      assert changeset.valid?
    end

    test "rejects an unknown state filter" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "trigger_config" => %{
              "threshold" => 10,
              "window_type" => "last_days",
              "window" => "30d",
              "states" => ["unknown"]
            }
          })
        )

      refute changeset.valid?
      assert errors_on(changeset).trigger_config
    end

    test "requires project_id, name, monitor_type, trigger_actions" do
      changeset = Alert.changeset(%Alert{}, %{})
      refute changeset.valid?
      errors = errors_on(changeset)
      assert "can't be blank" in errors.project_id
      assert "can't be blank" in errors.name
      assert "can't be blank" in errors.monitor_type
      assert "can't be blank" in errors.trigger_actions
    end

    test "rejects unknown monitor_type" do
      project = ProjectsFixtures.project_fixture()
      changeset = Alert.changeset(%Alert{}, valid_attrs(project, %{"monitor_type" => "bogus"}))
      refute changeset.valid?
      assert errors_on(changeset).monitor_type
    end

    test "accepts flaky_run_count monitor_type with integer threshold" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "monitor_type" => "flaky_run_count",
            "trigger_config" => %{"threshold" => 3, "window_type" => "last_days", "window" => "30d"}
          })
        )

      assert changeset.valid?
    end

    test "accepts a flaky_run_count alert with lt comparison" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "monitor_type" => "flaky_run_count",
            "trigger_config" => %{"threshold" => 1, "window_type" => "last_days", "window" => "30d", "comparison" => "lt"},
            "trigger_actions" => [%{"type" => "remove_label", "label" => "flaky"}]
          })
        )

      assert changeset.valid?
    end

    test "accepts a flakiness_rate alert with lte comparison" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "monitor_type" => "flakiness_rate",
            "trigger_config" => %{
              "threshold" => 5,
              "window_type" => "last_days",
              "window" => "30d",
              "comparison" => "lte"
            },
            "trigger_actions" => [%{"type" => "remove_label", "label" => "flaky"}]
          })
        )

      assert changeset.valid?
    end

    test "accepts a reliability_rate alert with percent threshold" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "monitor_type" => "reliability_rate",
            "trigger_config" => %{
              "threshold" => 90,
              "window_type" => "last_days",
              "window" => "30d",
              "comparison" => "lt"
            }
          })
        )

      assert changeset.valid?
    end

    test "rejects an unknown comparison" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "trigger_config" => %{
              "threshold" => 5,
              "window_type" => "last_days",
              "window" => "30d",
              "comparison" => "bogus"
            }
          })
        )

      refute changeset.valid?
      assert errors_on(changeset).trigger_config
    end

    test "rejects flakiness_rate config with threshold out of range" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "trigger_config" => %{"threshold" => 200, "window_type" => "last_days", "window" => "30d"}
          })
        )

      refute changeset.valid?
      assert errors_on(changeset).trigger_config
    end

    test "rejects flakiness_rate config without window" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{"trigger_config" => %{"threshold" => 10}})
        )

      refute changeset.valid?
      assert errors_on(changeset).trigger_config
    end

    test "accepts a flakiness_rate alert with rolling window_type" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "trigger_config" => %{
              "threshold" => 10,
              "window_type" => "rolling",
              "rolling_window_size" => 75
            }
          })
        )

      assert changeset.valid?
    end

    test "accepts a flaky_run_count alert with rolling window_type" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "monitor_type" => "flaky_run_count",
            "trigger_config" => %{
              "threshold" => 3,
              "window_type" => "rolling",
              "rolling_window_size" => 50
            }
          })
        )

      assert changeset.valid?
    end

    test "rejects rolling window_type without rolling_window_size" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "trigger_config" => %{"threshold" => 10, "window_type" => "rolling"}
          })
        )

      refute changeset.valid?
      assert errors_on(changeset).trigger_config
    end

    test "rejects rolling window_type with rolling_window_size above the cap" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "trigger_config" => %{
              "threshold" => 10,
              "window_type" => "rolling",
              "rolling_window_size" => 1001
            }
          })
        )

      refute changeset.valid?
      assert "rolling_window_size must be at most 1000" in errors_on(changeset).trigger_config
    end

    test "allows an existing alert with a legacy rolling window to be disabled" do
      project = ProjectsFixtures.project_fixture()

      alert =
        %Alert{id: UUIDv7.generate(), enabled: true}
        |> Alert.changeset(
          valid_attrs(project, %{
            "trigger_config" => %{
              "threshold" => 10,
              "window_type" => "rolling",
              "rolling_window_size" => 75
            }
          })
        )
        |> Ecto.Changeset.apply_changes()
        |> Map.put(:trigger_config, %{
          "threshold" => 10,
          "window_type" => "rolling",
          "rolling_window_size" => 1001
        })

      assert Alert.changeset(alert, %{enabled: false}).valid?
    end

    test "validates other edits to an existing alert with a legacy rolling window" do
      project = ProjectsFixtures.project_fixture()

      alert =
        %Alert{id: UUIDv7.generate(), enabled: true}
        |> Alert.changeset(
          valid_attrs(project, %{
            "trigger_config" => %{
              "threshold" => 10,
              "window_type" => "rolling",
              "rolling_window_size" => 75
            }
          })
        )
        |> Ecto.Changeset.apply_changes()
        |> Map.put(:trigger_config, %{
          "threshold" => 10,
          "window_type" => "rolling",
          "rolling_window_size" => 1001
        })

      changeset = Alert.changeset(alert, %{enabled: false, name: "Changed while disabling"})

      refute changeset.valid?
      assert "rolling_window_size must be at most 1000" in errors_on(changeset).trigger_config
    end

    test "rejects rolling window_type with non-positive rolling_window_size" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "trigger_config" => %{
              "threshold" => 10,
              "window_type" => "rolling",
              "rolling_window_size" => 0
            }
          })
        )

      refute changeset.valid?
      assert errors_on(changeset).trigger_config
    end

    test "accepts test_updated monitor with a non-empty events list" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "monitor_type" => "test_updated",
            "trigger_config" => %{"events" => ["marked_flaky", "state_changed_to_muted"]},
            "trigger_actions" => [%{"type" => "change_state", "state" => "muted"}]
          })
        )

      assert changeset.valid?
    end

    test "rejects test_updated monitor with an empty events list" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "monitor_type" => "test_updated",
            "trigger_config" => %{"events" => []},
            "trigger_actions" => [%{"type" => "change_state", "state" => "muted"}]
          })
        )

      refute changeset.valid?
      assert errors_on(changeset).trigger_config
    end

    test "rejects test_updated monitor without an events key" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "monitor_type" => "test_updated",
            "trigger_config" => %{},
            "trigger_actions" => [%{"type" => "change_state", "state" => "muted"}]
          })
        )

      refute changeset.valid?
      assert errors_on(changeset).trigger_config
    end

    test "rejects test_updated monitor with unknown event names" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "monitor_type" => "test_updated",
            "trigger_config" => %{"events" => ["marked_flaky", "fly_to_moon"]},
            "trigger_actions" => [%{"type" => "change_state", "state" => "muted"}]
          })
        )

      refute changeset.valid?
      assert errors_on(changeset).trigger_config
    end

    test "rejects unknown window_type" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "trigger_config" => %{
              "threshold" => 10,
              "window_type" => "weekly",
              "window" => "30d"
            }
          })
        )

      refute changeset.valid?
      assert errors_on(changeset).trigger_config
    end

    test "rejects trigger_config without an explicit window_type" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "trigger_config" => %{"threshold" => 10, "window" => "30d"}
          })
        )

      refute changeset.valid?
      assert errors_on(changeset).trigger_config
    end

    test "rejects rolling recovery_config with non-positive rolling_window_size" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "recovery_enabled" => true,
            "recovery_config" => %{"window_type" => "rolling", "rolling_window_size" => 0},
            "recovery_actions" => [%{"type" => "remove_label", "label" => "flaky"}]
          })
        )

      refute changeset.valid?
      assert errors_on(changeset).recovery_config
    end

    test "rejects rolling recovery_config without rolling_window_size" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "recovery_enabled" => true,
            "recovery_config" => %{"window_type" => "rolling"},
            "recovery_actions" => [%{"type" => "remove_label", "label" => "flaky"}]
          })
        )

      refute changeset.valid?
      assert errors_on(changeset).recovery_config
    end

    test "rejects last_days recovery_config without a window string" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "recovery_enabled" => true,
            "recovery_config" => %{"window_type" => "last_days"},
            "recovery_actions" => [%{"type" => "remove_label", "label" => "flaky"}]
          })
        )

      refute changeset.valid?
      assert errors_on(changeset).recovery_config
    end

    test "accepts a no-new-matches recovery condition over either window type" do
      project = ProjectsFixtures.project_fixture()

      for window <- [
            %{"window_type" => "rolling", "rolling_window_size" => 100},
            %{"window_type" => "last_days", "window" => "7d"}
          ] do
        changeset =
          Alert.changeset(
            %Alert{},
            valid_attrs(project, %{
              "recovery_enabled" => true,
              "recovery_config" => Map.put(window, "condition", "no_new_matches"),
              "recovery_actions" => [%{"type" => "change_state", "state" => "enabled"}]
            })
          )

        assert changeset.valid?
      end
    end

    test "rejects an unknown recovery condition" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "recovery_enabled" => true,
            "recovery_config" => %{"window_type" => "rolling", "rolling_window_size" => 5, "condition" => "always"},
            "recovery_actions" => [%{"type" => "change_state", "state" => "enabled"}]
          })
        )

      refute changeset.valid?
      assert errors_on(changeset).recovery_config
    end

    test "accepts rolling recovery_config with a positive rolling_window_size" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "recovery_enabled" => true,
            "recovery_config" => %{"window_type" => "rolling", "rolling_window_size" => 50},
            "recovery_actions" => [%{"type" => "remove_label", "label" => "flaky"}]
          })
        )

      assert changeset.valid?
    end

    test "keeps the larger rolling window cap for recovery" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "recovery_enabled" => true,
            "recovery_config" => %{"window_type" => "rolling", "rolling_window_size" => 500},
            "recovery_actions" => [%{"type" => "remove_label", "label" => "flaky"}]
          })
        )

      assert changeset.valid?
    end

    test "skips recovery validation when recovery is disabled" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "recovery_enabled" => false,
            "recovery_config" => %{"window_type" => "rolling", "rolling_window_size" => 0}
          })
        )

      assert changeset.valid?
    end
  end

  describe "cadence validation" do
    test "converts cadence values to seconds" do
      assert Alert.cadence_seconds("30s") == 30
      assert Alert.cadence_seconds("5m") == 300
      assert Alert.cadence_seconds("1h") == 3600
      assert Alert.cadence_seconds("invalid") == 300
    end

    test "accepts cadences at or under one hour" do
      project = ProjectsFixtures.project_fixture()

      for cadence <- ["30s", "5m", "60m", "1h"] do
        changeset = Alert.changeset(%Alert{}, valid_attrs(project, %{"cadence" => cadence}))
        assert changeset.valid?, "expected #{cadence} to be valid"
      end
    end

    test "rejects cadences over one hour" do
      project = ProjectsFixtures.project_fixture()

      for cadence <- ["90m", "2h", "24h"] do
        changeset = Alert.changeset(%Alert{}, valid_attrs(project, %{"cadence" => cadence}))
        refute changeset.valid?, "expected #{cadence} to be rejected"
        assert errors_on(changeset).cadence
      end
    end

    test "rejects malformed cadences" do
      project = ProjectsFixtures.project_fixture()

      for cadence <- ["abc", "5", "5d"] do
        changeset = Alert.changeset(%Alert{}, valid_attrs(project, %{"cadence" => cadence}))
        refute changeset.valid?, "expected #{inspect(cadence)} to be rejected"
        assert errors_on(changeset).cadence
      end
    end
  end

  describe "scoped_evaluation?/1" do
    test "returns true only for established rolling metric alerts" do
      established_at = DateTime.utc_now()

      assert Alert.scoped_evaluation?(%{
               monitor_type: "flakiness_rate",
               trigger_config: %{"window_type" => "rolling"},
               baseline_established_at: established_at
             })

      refute Alert.scoped_evaluation?(%{
               monitor_type: "flakiness_rate",
               trigger_config: %{"window_type" => "last_days"},
               baseline_established_at: established_at
             })

      refute Alert.scoped_evaluation?(%{
               monitor_type: "flakiness_rate",
               trigger_config: %{"window_type" => "rolling"},
               baseline_established_at: nil
             })
    end
  end

  describe "trigger_actions validation" do
    test "accepts a change_state action with valid state" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "trigger_actions" => [%{"type" => "change_state", "state" => "enabled"}]
          })
        )

      assert changeset.valid?
    end

    test "accepts a change_state action with skipped state" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "trigger_actions" => [%{"type" => "change_state", "state" => "skipped"}]
          })
        )

      assert changeset.valid?
    end

    test "rejects change_state action with invalid state" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "trigger_actions" => [%{"type" => "change_state", "state" => "bogus"}]
          })
        )

      refute changeset.valid?
      assert "contains invalid actions" in errors_on(changeset).trigger_actions
    end

    test "accepts a send_webhook action only for an endpoint of the project's account" do
      project = ProjectsFixtures.project_fixture()
      other_project = ProjectsFixtures.project_fixture()

      endpoint = fn account_id ->
        {:ok, endpoint, _} =
          Tuist.Webhooks.create_endpoint(account_id, %{
            "name" => "Amp",
            "url" => "https://example.com/amp",
            "event_types" => ["automation.triggered"]
          })

        endpoint
      end

      own = endpoint.(project.account_id)
      foreign = endpoint.(other_project.account_id)

      changeset = fn id ->
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{"trigger_actions" => [%{"type" => "send_webhook", "webhook_endpoint_id" => id}]})
        )
      end

      assert changeset.(own.id).valid?

      assert "references a webhook endpoint outside this account" in errors_on(changeset.(foreign.id)).trigger_actions

      assert "contains invalid actions" in errors_on(changeset.("not-a-uuid")).trigger_actions
    end

    test "accepts a send_slack action with channel and message" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "trigger_actions" => [
              %{"type" => "send_slack", "channel" => "C123", "message" => "hi"}
            ]
          })
        )

      assert changeset.valid?
    end

    test "accepts immediate, grouped and daily delivery for send_slack actions and rejects others" do
      project = ProjectsFixtures.project_fixture()

      valid? = fn delivery ->
        action = %{"type" => "send_slack", "channel" => "C123", "message" => "hi", "delivery" => delivery}
        Alert.changeset(%Alert{}, valid_attrs(project, %{"trigger_actions" => [action]})).valid?
      end

      assert valid?.("immediate")
      assert valid?.("grouped")
      assert valid?.("daily")
      refute valid?.("daily_digest")
      refute valid?.(nil)

      digest = %{"type" => "send_slack", "channel" => "C1", "message" => "hi", "delivery" => "grouped"}
      changeset = fn action -> Alert.changeset(%Alert{}, valid_attrs(project, %{"trigger_actions" => [action]})) end
      assert changeset.(Map.put(digest, "digest_message", "{{test_case.name}} {{event}}")).valid?
      refute changeset.(Map.put(digest, "digest_message", 42)).valid?
    end

    test "rejects send_slack action with empty channel" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "trigger_actions" => [%{"type" => "send_slack", "channel" => "", "message" => "hi"}]
          })
        )

      refute changeset.valid?
    end

    test "rejects send_slack action with empty message" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "trigger_actions" => [%{"type" => "send_slack", "channel" => "C123", "message" => ""}]
          })
        )

      refute changeset.valid?
    end

    test "accepts add_label and remove_label actions" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "trigger_actions" => [%{"type" => "add_label", "label" => "flaky"}],
            "recovery_enabled" => true,
            "recovery_config" => %{"window_type" => "last_days", "window" => "14d"},
            "recovery_actions" => [%{"type" => "remove_label", "label" => "flaky"}]
          })
        )

      assert changeset.valid?
    end

    test "rejects add_label without a label" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "trigger_actions" => [%{"type" => "add_label"}]
          })
        )

      refute changeset.valid?
    end

    test "rejects more than one change_state action in trigger_actions" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "trigger_actions" => [
              %{"type" => "change_state", "state" => "muted"},
              %{"type" => "change_state", "state" => "enabled"}
            ]
          })
        )

      refute changeset.valid?
      assert "can only contain one change_state action" in errors_on(changeset).trigger_actions
    end

    test "rejects duplicate add_label with same label" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "trigger_actions" => [
              %{"type" => "add_label", "label" => "flaky"},
              %{"type" => "add_label", "label" => "flaky"}
            ]
          })
        )

      refute changeset.valid?
      assert "can only contain one add_label action per label" in errors_on(changeset).trigger_actions
    end

    test "allows add_label with different labels" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{
            "trigger_actions" => [
              %{"type" => "add_label", "label" => "flaky"},
              %{"type" => "add_label", "label" => "slow"}
            ]
          })
        )

      assert changeset.valid?
    end

    test "rejects unknown action type" do
      project = ProjectsFixtures.project_fixture()

      changeset =
        Alert.changeset(
          %Alert{},
          valid_attrs(project, %{"trigger_actions" => [%{"type" => "fly_to_moon"}]})
        )

      refute changeset.valid?
    end
  end

  describe "foreign key" do
    test "rejects nonexistent project_id" do
      changeset = Alert.changeset(%Alert{}, valid_attrs(%{id: 999_999}))
      assert changeset.valid?
      {:error, changeset_with_error} = Repo.insert(changeset)
      assert "does not exist" in errors_on(changeset_with_error).project_id
    end
  end

  describe "event_driven?/1 and recovery_ledger?/1" do
    test "test_updated is event-driven and not part of the recovery ledger" do
      assert Alert.event_driven?("test_updated")
      assert Alert.event_driven?(%Alert{monitor_type: "test_updated"})
      refute Alert.recovery_ledger?("test_updated")
    end

    test "metric monitors drive the recovery ledger and are not event-driven" do
      for monitor_type <- ~w(flakiness_rate flaky_run_count reliability_rate) do
        assert Alert.recovery_ledger?(monitor_type)
        assert Alert.recovery_ledger?(%Alert{monitor_type: monitor_type})
        refute Alert.event_driven?(monitor_type)
      end
    end

    test "unknown monitor types are neither event-driven nor recovery-ledger" do
      refute Alert.event_driven?("legacy_unknown")
      refute Alert.recovery_ledger?("legacy_unknown")
    end
  end
end
