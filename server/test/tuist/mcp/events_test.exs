defmodule Tuist.MCP.EventsTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import Ecto.Query

  alias Boruta.Ecto.Token
  alias Tuist.Accounts.AgentAuthCredential
  alias Tuist.Accounts.AgentRegistration
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Automations
  alias Tuist.Bazel
  alias Tuist.IngestRepo
  alias Tuist.MCP.Events
  alias Tuist.MCP.Events.Callback
  alias Tuist.MCP.Events.Payload
  alias Tuist.MCP.Events.Publisher
  alias Tuist.MCP.Events.Subscription
  alias Tuist.MCP.Events.Workers.DeliveryWorker
  alias Tuist.MCP.Events.Workers.FanoutWorker
  alias Tuist.MCP.Events.Workers.PruneExpiredSubscriptionsWorker
  alias Tuist.OAuth.Clients
  alias Tuist.OAuth2.SSRFGuard
  alias Tuist.Repo
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.GradleFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.RunsFixtures
  alias TuistWeb.AuthenticationPlug

  setup :set_mimic_from_context

  @events_meta %{
    "io.modelcontextprotocol/clientCapabilities" => %{
      "extensions" => %{"io.modelcontextprotocol/events" => %{}}
    }
  }

  test "legacy subscriptions retain IDs, refresh verification and idempotent unsubscribe alongside opt-ins" do
    user = AccountsFixtures.user_fixture(preload: [:account])
    token = claimed_token_fixture(user)

    conn =
      :post
      |> Phoenix.ConnTest.build_conn("/mcp")
      |> Plug.Conn.assign(:current_user, user)
      |> Plug.Conn.assign(:current_subject, %AuthenticatedAccount{
        account: user.account,
        scopes: token.scopes,
        all_projects: true,
        token_id: token.id
      })

    params = %{
      "name" => "ci_job.failed",
      "arguments" => %{"account_handle" => user.account.name},
      "delivery" => %{
        "mode" => "webhook",
        "url" => "https://example.com/events",
        "secret" => "whsec_" <> Base.encode64(:crypto.strong_rand_bytes(32))
      }
    }

    expect(Callback, :verify, 2, fn _url, _secret, _id -> :ok end)
    assert {:ok, %{"id" => legacy_id}} = Events.subscribe(conn, params)
    assert {:ok, %{"id" => ^legacy_id}} = Events.subscribe(conn, params)

    digest =
      :crypto.hash(:sha256, "#{user.id}:#{token.id}:https://example.com/events:ci_job.failed:account:#{user.account.id}")

    assert legacy_id == "sub_" <> Base.url_encode64(digest, padding: false)
    assert Repo.get!(Subscription, legacy_id).protocol == :legacy

    extension_params = Map.put(params, "_meta", @events_meta)
    assert {:ok, %{"id" => extension_id}} = Events.subscribe(conn, extension_params)
    refute extension_id == legacy_id
    assert Repo.get!(Subscription, extension_id).protocol == :extension
    assert Repo.get!(Subscription, legacy_id).protocol == :legacy

    assert :ok =
             Publisher.publish(
               "ci_job.failed",
               %{
                 "account_id" => user.account.id,
                 "workflow_job_id" => "job-1",
                 "workflow_run_id" => "run-1"
               },
               "mixed-source"
             )

    fanout = Repo.one!(from job in Oban.Job, where: job.worker == ^inspect(FanoutWorker))
    assert :ok = FanoutWorker.perform(fanout)
    deliveries = Repo.all(from job in Oban.Job, where: job.worker == ^inspect(DeliveryWorker))
    assert length(deliveries) == 2
    legacy_delivery = Enum.find(deliveries, &(&1.args["subscription_id"] == legacy_id))
    extension_delivery = Enum.find(deliveries, &(&1.args["subscription_id"] == extension_id))
    assert legacy_delivery.args["message_id"] == legacy_delivery.args["event_id"]
    refute extension_delivery.args["message_id"] == extension_delivery.args["event_id"]
    refute legacy_delivery.args["event_id"] == extension_delivery.args["event_id"]

    assert {:ok, %{}} = Events.unsubscribe(conn, extension_params)
    assert {:error, -32_023, _, _} = Events.unsubscribe(conn, extension_params)
    assert Repo.get!(Subscription, legacy_id)
    assert {:ok, %{}} = Events.unsubscribe(conn, params)
    assert {:ok, %{}} = Events.unsubscribe(conn, params)

    for {reason, legacy_reason} <- [
          {:timeout, "timeout"},
          {:connection_refused, "unreachable"},
          {:http_5xx, "challenge_failed"},
          {:invalid_url, "invalid_url"}
        ] do
      expect(Callback, :verify, fn _url, _secret, _id -> {:error, reason} end)

      assert {:error, -32_015, "Callback verification failed", %{"reason" => ^legacy_reason}} =
               Events.subscribe(conn, params)
    end
  end

  test "pre-upgrade subscriptions retain webhook identities, 410 and timeout removal, and silent revocation" do
    user = AccountsFixtures.user_fixture(preload: [:account])
    project = ProjectsFixtures.project_fixture(account: user.account)
    token = claimed_token_fixture(user)

    for outcome <- [:gone, :timeout, :revoked] do
      subscription =
        %Subscription{}
        |> Subscription.changeset(%{
          id: "sub_legacy_#{outcome}",
          user_id: user.id,
          account_token_id: token.id,
          account_id: user.account.id,
          project_id: project.id,
          event_name: "build.failed",
          callback_url: "https://example.com/events",
          signing_secret: "whsec_" <> Base.encode64(:crypto.strong_rand_bytes(32)),
          refresh_before: DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.truncate(:second)
        })
        |> Repo.insert!()

      source = "legacy:#{outcome}"

      assert :ok =
               Publisher.publish(
                 "build.failed",
                 %{"project_id" => project.id, "build_system" => "xcode", "build_id" => Ecto.UUID.generate()},
                 source
               )

      fanout =
        Repo.one!(
          from job in Oban.Job,
            where: job.worker == ^inspect(FanoutWorker) and fragment("?->>'source_id' = ?", job.args, ^source)
        )

      assert :ok = FanoutWorker.perform(fanout)

      delivery =
        Repo.one!(
          from job in Oban.Job,
            where:
              job.worker == ^inspect(DeliveryWorker) and fragment("?->>'subscription_id' = ?", job.args, ^subscription.id)
        )

      expected_id = "evt_" <> Base.url_encode64(:crypto.hash(:sha256, "#{subscription.id}:#{source}"), padding: false)
      assert delivery.args["body"]["eventId"] == expected_id
      assert delivery.args["message_id"] == expected_id

      case outcome do
        :gone ->
          expect(Callback, :post, fn _, _, id, ^expected_id, _ ->
            Repo.update_all(from(s in Subscription, where: s.id == ^id),
              set: [refresh_before: DateTime.add(subscription.refresh_before, 60)]
            )

            {:ok, %Req.Response{status: 410}}
          end)

          assert :ok = DeliveryWorker.perform(delivery)
          assert Repo.get(Subscription, subscription.id)

          expect(Callback, :post, fn _url, _secret, _id, ^expected_id, _body -> {:ok, %Req.Response{status: 410}} end)
          # An already queued pre-upgrade job has no message_id either.
          assert :ok = DeliveryWorker.perform(%{delivery | args: Map.delete(delivery.args, "message_id")})

        :timeout ->
          expect(Callback, :post, fn _, _, _, _, _ -> {:error, %Req.TransportError{reason: :timeout}} end)
          assert {:error, :timeout} = DeliveryWorker.perform(delivery)
          assert Repo.get!(Subscription, subscription.id).consecutive_timeouts == 1
          expect(Callback, :post, fn _, _, _, _, _ -> {:ok, %Req.Response{status: 503}} end)
          assert {:error, {:callback_status, 503}} = DeliveryWorker.perform(delivery)
          assert %{consecutive_timeouts: 0, first_timeout_at: nil} = Repo.get!(Subscription, subscription.id)

          Repo.update_all(from(s in Subscription, where: s.id == ^subscription.id),
            set: [consecutive_timeouts: 1, first_timeout_at: DateTime.add(DateTime.utc_now(), -301, :second)]
          )

          expect(Callback, :post, 2, fn _url, _secret, _id, ^expected_id, _body -> {:error, :timeout} end)
          assert {:error, :timeout} = DeliveryWorker.perform(delivery)
          assert Repo.get!(Subscription, subscription.id)
          assert :ok = DeliveryWorker.perform(delivery)

        :revoked ->
          Repo.update_all(from(registration in AgentRegistration, where: registration.account_token_id == ^token.id),
            set: [status: :revoked]
          )

          reject(Callback, :post, 5)
          assert :ok = DeliveryWorker.perform(delivery)
      end

      refute Repo.get(Subscription, subscription.id)
    end
  end

  test "expired subscriptions compete for a slot, live refreshes do not" do
    user = AccountsFixtures.user_fixture(preload: [:account])
    token = claimed_token_fixture(user)
    subject = %AuthenticatedAccount{account: user.account, scopes: token.scopes, all_projects: true, token_id: token.id}
    conn = %{assigns: %{current_user: user, current_subject: subject}}
    stub(Callback, :verify, fn _, _, _ -> :ok end)

    params = fn n ->
      %{
        "_meta" => @events_meta,
        "name" => "ci_job.failed",
        "arguments" => %{"account_handle" => user.account.name},
        "delivery" => %{
          "mode" => "webhook",
          "url" => "https://example.com/#{n}",
          "secret" => "whsec_" <> Base.encode64(:crypto.strong_rand_bytes(32))
        }
      }
    end

    assert {:ok, %{"id" => id}} = Events.subscribe(conn, params.(0))
    Repo.update_all(from(s in Subscription, where: s.id == ^id), set: [refresh_before: DateTime.utc_now(:second)])
    for n <- 1..25, do: assert({:ok, _} = Events.subscribe(conn, params.(n)))
    assert {:ok, _} = Events.subscribe(conn, params.(25))
    assert {:error, -32_025, _, _} = Events.subscribe(conn, params.(0))
    assert {:ok, _} = Events.unsubscribe(conn, params.(25))
    assert {:ok, %{"id" => ^id}} = Events.subscribe(conn, params.(0))
  end

  test "endpoint verification covers refreshes but never another principal" do
    expect(Callback, :verify, 2, fn "https://example.com/events", _secret, _id -> :ok end)

    for _ <- 1..2 do
      user = AccountsFixtures.user_fixture(preload: [:account])
      token = claimed_token_fixture(user)

      conn =
        :post
        |> Phoenix.ConnTest.build_conn("/mcp")
        |> Plug.Conn.assign(:current_user, user)
        |> Plug.Conn.assign(:current_subject, %AuthenticatedAccount{
          account: user.account,
          scopes: token.scopes,
          all_projects: true,
          token_id: token.id
        })

      params = %{
        "_meta" => @events_meta,
        "name" => "ci_job.failed",
        "arguments" => %{"account_handle" => user.account.name},
        "delivery" => %{
          "mode" => "webhook",
          "url" => "https://example.com/events",
          "secret" => "whsec_" <> Base.encode64(:crypto.strong_rand_bytes(32))
        }
      }

      assert {:ok, %{"id" => id}} = Events.subscribe(conn, params)
      assert {:ok, %{"id" => ^id}} = Events.subscribe(conn, params)
    end
  end

  defp claimed_token_fixture(user, account \\ nil) do
    token = AccountsFixtures.account_token_fixture(account: account || user.account, scopes: ["mcp"])

    Repo.insert!(%AgentRegistration{
      registration_type: :agent_provider,
      status: :claimed,
      requested_credential_type: :api_key,
      claim_token_hash: :crypto.strong_rand_bytes(32),
      claim_token_expires_at: DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.truncate(:second),
      claimed_at: DateTime.truncate(DateTime.utc_now(), :second),
      claimed_by_user_id: user.id,
      account_token_id: token.id
    })

    token
  end

  describe "automation events" do
    setup do
      user = AccountsFixtures.user_fixture(preload: [:account])
      project = ProjectsFixtures.project_fixture(account: user.account)
      token = claimed_token_fixture(user)
      {:ok, alert} = Automations.create_alert(%{Automations.default_alert_attrs(project.id) | name: "Selected"})

      conn =
        :post
        |> Phoenix.ConnTest.build_conn("/mcp")
        |> Plug.Conn.assign(:current_user, user)
        |> Plug.Conn.assign(:current_subject, %AuthenticatedAccount{
          account: user.account,
          scopes: token.scopes,
          all_projects: true,
          token_id: token.id
        })

      params = %{
        "_meta" => @events_meta,
        "name" => "automation.triggered",
        "arguments" => %{
          "account_handle" => user.account.name,
          "project_handle" => project.name,
          "automation_id" => alert.id
        },
        "delivery" => %{
          "mode" => "webhook",
          "url" => "https://example.com/events",
          "secret" => "whsec_" <> Base.encode64(:crypto.strong_rand_bytes(32))
        }
      }

      %{conn: conn, params: params, project: project, alert: alert}
    end

    test "requires an existing automation in the authorized project", %{conn: conn, params: params, project: project} do
      other = ProjectsFixtures.project_fixture(account: project.account)
      args = params["arguments"]

      for invalid <- [Map.delete(args, "automation_id"), %{args | "automation_id" => "bad"}, Map.put(args, "extra", true)] do
        assert {:error, -32_602, _} = Events.subscribe(conn, %{params | "arguments" => invalid})
      end

      for forbidden <- [%{args | "project_handle" => other.name}, %{args | "automation_id" => UUIDv7.generate()}] do
        assert {:error, -32_024, _} = Events.subscribe(conn, %{params | "arguments" => forbidden})
      end

      subject = %{conn.assigns.current_subject | all_projects: false, project_ids: [other.id]}
      assert {:error, -32_024, _} = Events.subscribe(Plug.Conn.assign(conn, :current_subject, subject), params)
    end

    test "a recovery retries failed fan-out and deduplicates a retry after the ledger write fails", %{
      conn: conn,
      params: params,
      alert: alert
    } do
      expect(Callback, :verify, fn _, _, _ -> :ok end)
      assert {:ok, _} = Events.subscribe(conn, %{params | "name" => "automation.recovered"})
      now = NaiveDateTime.utc_now()

      event = %{
        alert: alert,
        alert_id: alert.id,
        job_id: 92,
        test_case_id: Ecto.UUID.generate(),
        triggered_at: now,
        recovered_at: now,
        status: "recovered"
      }

      stub(Repo, :transaction, &Mimic.call_original(Repo, :transaction, [&1]))
      stub(IngestRepo, :insert_all, &Mimic.call_original(IngestRepo, :insert_all, [&1, &2]))
      expect(Repo, :transaction, fn _ -> {:error, :queue_unavailable} end)
      expect(IngestRepo, :insert_all, fn _, _ -> raise "ledger unavailable" end)
      assert {:error, :queue_unavailable} = Automations.create_alert_event(event)
      assert_raise RuntimeError, "ledger unavailable", fn -> Automations.create_alert_event(event) end
      assert :ok = Automations.create_alert_event(event)
      assert [_] = Repo.all(from job in Oban.Job, where: job.worker == ^inspect(FanoutWorker))
    end

    test "sharing an automation preserves the original subscription without widening it", %{
      conn: conn,
      project: project,
      params: params,
      alert: alert
    } do
      other = ProjectsFixtures.project_fixture(account: project.account)
      expect(Callback, :verify, fn _, _, _ -> :ok end)
      assert {:ok, %{"id" => id}} = Events.subscribe(conn, params)
      assert {:ok, rule} = Automations.AccountRules.promote(project.account_id, alert, :all, %{})
      sibling = Enum.find(rule.alerts, &(&1.project_id == other.id))

      for binding <- [sibling, alert] do
        data = %{"project_id" => binding.project_id, "automation_id" => binding.id}
        assert :ok = Publisher.publish(params["name"], data, binding.id)
      end

      [fanout] = Repo.all(from job in Oban.Job, where: job.worker == ^inspect(FanoutWorker))
      assert :ok = FanoutWorker.perform(fanout)
      [delivery] = Repo.all(from job in Oban.Job, where: job.worker == ^inspect(DeliveryWorker))

      expect(Callback, :post, fn _, _, ^id, _, body ->
        assert JSON.decode!(body)["data"]["automation_id"] == alert.id
        {:ok, %Req.Response{status: 200}}
      end)

      assert :ok = DeliveryWorker.perform(delivery)
    end

    test "isolates subscriptions and retries by automation and event, and checks ownership at delivery", %{
      conn: conn,
      project: project,
      params: params,
      alert: alert
    } do
      {:ok, second} = Automations.create_alert(%{Automations.default_alert_attrs(project.id) | name: "Other"})
      expect(Callback, :verify, fn _, _, _ -> :ok end)
      assert {:ok, %{"id" => id}} = Events.subscribe(conn, params)
      assert {:ok, %{"id" => ^id}} = Events.subscribe(conn, params)
      assert {:ok, %{"id" => recovery}} = Events.subscribe(conn, %{params | "name" => "automation.recovered"})
      refute recovery == id

      data = %{"project_id" => project.id, "automation_id" => second.id}
      assert :ok = Publisher.publish(params["name"], data, "unmatched")
      refute Repo.exists?(from job in Oban.Job, where: job.worker == ^inspect(FanoutWorker))

      second_params = put_in(params, ["arguments", "automation_id"], second.id)
      assert {:ok, %{"id" => second_id}} = Events.subscribe(conn, second_params)
      refute second_id == id

      for _ <- 1..2 do
        assert :ok = Publisher.publish(params["name"], %{data | "automation_id" => alert.id}, "source")
      end

      [fanout] = Repo.all(from job in Oban.Job, where: job.worker == ^inspect(FanoutWorker))
      assert :ok = FanoutWorker.perform(fanout)
      assert :ok = FanoutWorker.perform(fanout)
      [delivery] = Repo.all(from job in Oban.Job, where: job.worker == ^inspect(DeliveryWorker))
      assert delivery.args["subscription_id"] == id
      assert {:discard, :invalid_target} = DeliveryWorker.perform(put_in(delivery.args["subscription_id"], second_id))

      expect(Callback, :post, fn _url, _secret, ^id, _message, body ->
        assert JSON.decode!(body)["data"] ==
                 Map.put(
                   params["arguments"],
                   "url",
                   "#{Tuist.Environment.app_url()}/#{project.account.name}/automations/rules/#{alert.id}"
                 )

        {:ok, %Req.Response{status: 200}}
      end)

      assert :ok = DeliveryWorker.perform(delivery)
      assert {:ok, %{}} = Events.unsubscribe(conn, second_params)
      refute Repo.get(Subscription, second_id)

      other = ProjectsFixtures.project_fixture(account: project.account)
      Repo.update!(Ecto.Changeset.change(alert, project_id: other.id))
      expect_termination(id)
      assert :ok = DeliveryWorker.perform(delivery)
      refute Repo.get(Subscription, id)
      assert {:ok, _} = Automations.delete_alert(alert)
      refute Repo.get(Subscription, recovery)
    end

    test "both payload contracts allow at most one resource ID and omit other data", %{params: params} do
      args = params["arguments"]
      handles = {args["account_handle"], args["project_handle"]}

      for name <- ~w(automation.triggered automation.recovered) do
        descriptor = Enum.find(Events.list()["events"], &(&1["name"] == name))
        input = JSV.build!(descriptor["inputSchema"])
        assert {:ok, ^args} = JSV.validate(args, input)
        assert {:error, _} = JSV.validate(Map.delete(args, "automation_id"), input)
        schema = JSV.build!(descriptor["payloadSchema"])
        data = %{"automation_id" => args["automation_id"], "message" => "private"}
        base = Payload.data(name, data, handles)
        assert Map.delete(base, "url") == args
        assert {:ok, ^base} = JSV.validate(base, schema)

        for field <- ~w(test_case_id test_run_id build_id preview_id) do
          payload = Payload.data(name, Map.put(data, field, "123"), handles)
          assert payload == Map.put(base, field, "123")
          assert {:ok, ^payload} = JSV.validate(payload, schema)
        end

        extra = %{"build_id" => "123", "preview_id" => "456"}
        assert {:error, _} = JSV.validate(Map.merge(base, extra), schema)
        assert Payload.data(name, Map.merge(data, extra), handles) == base
      end
    end
  end

  test "a browser-authorized user can subscribe, refresh, and unsubscribe" do
    user = AccountsFixtures.user_fixture(preload: [:account])
    project = ProjectsFixtures.project_fixture(account: user.account)

    {:ok, client} =
      Clients.create_client(%{redirect_uris: ["https://example.com/callback"], name: "events-test-client"})

    claims = %{
      "type" => "account",
      "user_id" => user.id,
      "client_id" => client.id,
      "scopes" => ["project:tests:read"],
      "all_projects" => true
    }

    {:ok, token, _claims} =
      Tuist.Guardian.encode_and_sign(user.account, claims, token_type: "access_token", ttl: {1, :hour})

    Repo.insert!(%Token{
      type: "access_token",
      value: token,
      refresh_token: Ecto.UUID.generate(),
      client_id: client.id,
      sub: to_string(user.id),
      scope: "project:tests:read"
    })

    subject = %AuthenticatedAccount{
      account: user.account,
      scopes: ["project:tests:read"],
      all_projects: true,
      issued_by: user
    }

    conn =
      :post
      |> Phoenix.ConnTest.build_conn("/mcp")
      |> Plug.Conn.put_req_header("authorization", "Bearer #{token}")
      |> Plug.Conn.assign(:current_subject, subject)

    params = %{
      "_meta" => @events_meta,
      "name" => "test_case.marked_flaky",
      "ttlMs" => 1,
      "arguments" => %{"account_handle" => user.account.name, "project_handle" => project.name},
      "delivery" => %{
        "mode" => "webhook",
        "url" => "https://example.com/events",
        "secret" => "whsec_" <> Base.encode64(:crypto.strong_rand_bytes(32))
      }
    }

    expect(Callback, :verify, fn "https://example.com/events", _secret, _id -> :ok end)

    assert {:ok, %{"id" => id, "refreshBefore" => refresh_before}} = Events.subscribe(conn, params)
    assert {:ok, refresh_before, _offset} = DateTime.from_iso8601(refresh_before)
    assert DateTime.diff(refresh_before, DateTime.utc_now()) > 3500
    assert %Subscription{oauth_client_id: client_id, account_token_id: nil} = Repo.get!(Subscription, id)
    assert client_id == client.id

    assert {:ok, %{"id" => ^id}} = Events.subscribe(conn, params)
    assert {:ok, %{}} = Events.unsubscribe(conn, params)
    assert Repo.get(Subscription, id) == nil
    assert {:error, -32_023, _, %{"kind" => "subscription"}} = Events.unsubscribe(conn, params)
  end

  test "a claimed auth.md agent can subscribe and keeps delivery across token rotation" do
    user = AccountsFixtures.user_fixture(preload: [:account])
    project = ProjectsFixtures.project_fixture(account: user.account)

    registration =
      Repo.insert!(%AgentRegistration{
        registration_type: :anonymous,
        status: :claimed,
        requested_credential_type: :access_token,
        claim_token_hash: :crypto.strong_rand_bytes(32),
        claim_token_expires_at: DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.truncate(:second),
        claimed_at: DateTime.truncate(DateTime.utc_now(), :second),
        claimed_by_user_id: user.id
      })

    issue_token = fn ->
      {:ok, bearer, claims} =
        Tuist.Guardian.encode_and_sign(
          user.account,
          %{
            "type" => "account",
            "user_id" => user.id,
            "agent_registration_id" => registration.id,
            "scopes" => ["mcp"],
            "all_projects" => true
          },
          token_type: "access_token",
          ttl: {1, :hour}
        )

      credential =
        %{agent_registration_id: registration.id, jti: claims["jti"], expires_at: DateTime.add(DateTime.utc_now(), 3600)}
        |> AgentAuthCredential.create_changeset()
        |> Repo.insert!()

      {bearer, credential}
    end

    authenticate = fn bearer ->
      :post
      |> Phoenix.ConnTest.build_conn("/mcp")
      |> Plug.Conn.put_req_header("authorization", "Bearer #{bearer}")
      |> AuthenticationPlug.call(AuthenticationPlug.init(:load_authenticated_subject))
    end

    {bearer, first_credential} = issue_token.()
    conn = authenticate.(bearer)
    assert conn.assigns.current_user.id == user.id

    params = %{
      "_meta" => @events_meta,
      "name" => "test_run.failed",
      "arguments" => %{"account_handle" => user.account.name, "project_handle" => project.name},
      "delivery" => %{
        "mode" => "webhook",
        "url" => "https://example.com/events",
        "secret" => "whsec_" <> Base.encode64(:crypto.strong_rand_bytes(32))
      }
    }

    expect(Callback, :verify, fn _url, _secret, _id -> :ok end)
    assert {:ok, %{"id" => id}} = Events.subscribe(conn, params)
    assert %Subscription{agent_registration_id: registration_id} = Repo.get!(Subscription, id)
    assert registration_id == registration.id

    {rotated_bearer, rotated_credential} = issue_token.()

    first_credential
    |> AgentAuthCredential.revoke_changeset(DateTime.truncate(DateTime.utc_now(), :second))
    |> Repo.update!()

    rotated_conn = authenticate.(rotated_bearer)
    assert {:ok, %{"id" => ^id}} = Events.subscribe(rotated_conn, params)

    assert :ok =
             Publisher.publish(
               "test_run.failed",
               %{"project_id" => project.id, "test_run_id" => Ecto.UUID.generate()},
               id
             )

    fanout = Repo.one!(from job in Oban.Job, where: job.worker == ^inspect(FanoutWorker))
    assert :ok = FanoutWorker.perform(fanout)
    delivery = Repo.one!(from job in Oban.Job, where: job.worker == ^inspect(DeliveryWorker))

    expect(Callback, :post, fn _url, _secret, _id, _event_id, _body -> {:ok, %Req.Response{status: 200}} end)
    assert :ok = DeliveryWorker.perform(delivery)

    rotated_credential
    |> AgentAuthCredential.revoke_changeset(DateTime.truncate(DateTime.utc_now(), :second))
    |> Repo.update!()

    expect_termination(id)
    assert :ok = DeliveryWorker.perform(delivery)
    assert Repo.get(Subscription, id) == nil
  end

  test "an agent can subscribe to each failure event with the required scope" do
    user = AccountsFixtures.user_fixture(preload: [:account])
    project = ProjectsFixtures.project_fixture(account: user.account)
    token = claimed_token_fixture(user)

    subject = %AuthenticatedAccount{
      account: user.account,
      scopes: token.scopes,
      all_projects: true,
      token_id: token.id
    }

    conn =
      :post
      |> Phoenix.ConnTest.build_conn("/mcp")
      |> Plug.Conn.assign(:current_subject, subject)
      |> Plug.Conn.assign(:current_user, user)

    expect(Callback, :verify, fn "https://example.com/events", _secret, _id -> :ok end)

    for name <- ["build.failed", "test_run.failed", "ci_job.failed"] do
      arguments =
        if name == "ci_job.failed" do
          %{"account_handle" => user.account.name}
        else
          %{"account_handle" => user.account.name, "project_handle" => project.name}
        end

      assert {:ok, %{"id" => id}} =
               Events.subscribe(conn, %{
                 "_meta" => @events_meta,
                 "name" => name,
                 "arguments" => arguments,
                 "delivery" => %{
                   "mode" => "webhook",
                   "url" => "https://example.com/events",
                   "secret" => "whsec_" <> Base.encode64(:crypto.strong_rand_bytes(32))
                 }
               })

      subscription = Subscription |> Repo.get!(id) |> Repo.preload([:user, :account, :project, :account_token])
      assert %Subscription{event_name: ^name, account_id: account_id} = subscription
      assert account_id == user.account.id
      assert subscription.user.id == user.id
      assert subscription.account.id == user.account.id
      assert subscription.account_token.id == token.id
      assert is_nil(subscription.project) == (name == "ci_job.failed")
    end
  end

  test "a built-in OAuth client keeps delivery after its access token expires" do
    user = AccountsFixtures.user_fixture(preload: [:account])
    project = ProjectsFixtures.project_fixture(account: user.account)
    static_client_id = Ecto.UUID.generate()
    stub(Tuist.Environment, :oauth_client_id, fn -> static_client_id end)
    client = Clients.public!()

    claims = %{
      "type" => "account",
      "user_id" => user.id,
      "client_id" => client.id,
      "scopes" => ["project:builds:read"],
      "all_projects" => true
    }

    {:ok, bearer, _claims} =
      Tuist.Guardian.encode_and_sign(user.account, claims, token_type: "access_token", ttl: {1, :hour})

    subject = %AuthenticatedAccount{
      account: user.account,
      scopes: ["project:builds:read"],
      all_projects: true,
      issued_by: user
    }

    conn =
      :post
      |> Phoenix.ConnTest.build_conn("/mcp")
      |> Plug.Conn.put_req_header("authorization", "Bearer #{bearer}")
      |> Plug.Conn.assign(:current_subject, subject)

    original_grant =
      Repo.insert!(%Token{
        type: "access_token",
        value: bearer,
        refresh_token: Ecto.UUID.generate(),
        client_id: client.id,
        sub: to_string(user.id),
        scope: "project:builds:read",
        expires_at: System.system_time(:second) - 60
      })

    expect(Callback, :verify, fn _url, _secret, _id -> :ok end)

    params = %{
      "_meta" => @events_meta,
      "name" => "build.failed",
      "arguments" => %{"account_handle" => user.account.name, "project_handle" => project.name},
      "delivery" => %{
        "mode" => "webhook",
        "url" => "https://example.com/events",
        "secret" => "whsec_" <> Base.encode64(:crypto.strong_rand_bytes(32))
      }
    }

    assert {:ok, %{"id" => id}} = Events.subscribe(conn, params)

    assert %Subscription{oauth_client_id: client_id, oauth_grant_id: grant_id} = Repo.get!(Subscription, id)
    assert client_id == client.id
    assert grant_id == original_grant.id

    assert :ok =
             Publisher.publish(
               "build.failed",
               %{"project_id" => project.id, "build_system" => "xcode", "build_id" => Ecto.UUID.generate()},
               "xcode:sample"
             )

    fanout_job = Repo.one!(from job in Oban.Job, where: job.worker == ^inspect(FanoutWorker))
    assert :ok = FanoutWorker.perform(fanout_job)

    stub(SSRFGuard, :pin, fn _url -> {:ok, "https://203.0.113.10/events", "example.com"} end)
    stub(SSRFGuard, :connect_options, fn _host -> [] end)
    expect(Req, :post, 2, fn _url, _options -> {:ok, %Req.Response{status: 200}} end)

    delivery_job = Repo.one!(from job in Oban.Job, where: job.worker == ^inspect(DeliveryWorker))
    assert :ok = DeliveryWorker.perform(delivery_job)

    {:ok, rotated_bearer, _claims} =
      Tuist.Guardian.encode_and_sign(user.account, claims, token_type: "access_token", ttl: {1, :hour})

    rotated_grant =
      Repo.insert!(%Token{
        type: "access_token",
        value: rotated_bearer,
        previous_token: bearer,
        refresh_token: Ecto.UUID.generate(),
        client_id: client.id,
        sub: to_string(user.id),
        scope: "project:builds:read"
      })

    original_grant
    |> Ecto.Changeset.change(refresh_token_revoked_at: DateTime.utc_now())
    |> Repo.update!()

    rotated_conn = Plug.Conn.put_req_header(conn, "authorization", "Bearer #{rotated_bearer}")
    assert {:ok, %{"id" => ^id}} = Events.subscribe(rotated_conn, params)
    assert Repo.aggregate(Subscription, :count, :id) == 1

    assert :ok = DeliveryWorker.perform(delivery_job)

    Repo.insert!(%Token{
      type: "access_token",
      value: Ecto.UUID.generate(),
      refresh_token: Ecto.UUID.generate(),
      client_id: client.id,
      sub: to_string(user.id),
      scope: "project:builds:read"
    })

    rotated_grant
    |> Ecto.Changeset.change(refresh_token_revoked_at: DateTime.utc_now())
    |> Repo.update!()

    expect_termination(id)
    assert :ok = DeliveryWorker.perform(delivery_job)
    assert Repo.get(Subscription, id) == nil
    assert {:error, -32_024, "Forbidden"} = Events.unsubscribe(rotated_conn, params)
  end

  test "a published flaky test event reaches the signed callback" do
    user = AccountsFixtures.user_fixture(preload: [:account])
    project = ProjectsFixtures.project_fixture(account: user.account)

    token = claimed_token_fixture(user)

    subscription =
      %Subscription{}
      |> Subscription.changeset(%{
        id: "sub_" <> Ecto.UUID.generate(),
        protocol: :extension,
        user_id: user.id,
        account_token_id: token.id,
        account_id: user.account.id,
        project_id: project.id,
        event_name: "test_case.marked_flaky",
        callback_url: "https://example.com/events",
        signing_secret: "whsec_" <> Base.encode64(:crypto.strong_rand_bytes(32)),
        refresh_before: DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.truncate(:second)
      })
      |> Repo.insert!()

    test_case_id = Ecto.UUID.generate()
    source_id = Ecto.UUID.generate()

    assert :ok =
             Publisher.publish(
               "test_case.marked_flaky",
               %{"project_id" => project.id, "test_case_id" => test_case_id},
               source_id
             )

    fanout_job = Repo.one!(from job in Oban.Job, where: job.worker == ^inspect(FanoutWorker))
    assert :ok = FanoutWorker.perform(fanout_job)

    delivery_job = Repo.one!(from job in Oban.Job, where: job.worker == ^inspect(DeliveryWorker))

    expect(SSRFGuard, :pin, fn "https://example.com/events" ->
      {:ok, "https://203.0.113.10/events", "example.com"}
    end)

    expect(SSRFGuard, :connect_options, fn "example.com" -> [] end)

    expect(Req, :post, fn "https://203.0.113.10/events", options ->
      headers = Map.new(options[:headers])
      body = options[:body]

      assert headers["x-mcp-subscription-id"] == subscription.id
      assert headers["webhook-id"] == delivery_job.args["message_id"]
      refute headers["webhook-id"] == delivery_job.args["event_id"]

      assert headers["webhook-signature"] ==
               Callback.sign(headers["webhook-id"], headers["webhook-timestamp"], body, subscription.signing_secret)

      assert %{"name" => "test_case.marked_flaky", "data" => %{"test_case_id" => ^test_case_id}} =
               JSON.decode!(body)

      {:ok, %Req.Response{status: 200}}
    end)

    assert :ok = DeliveryWorker.perform(delivery_job)

    legacy_job = %{delivery_job | args: Map.delete(delivery_job.args, "message_id")}

    expect(Callback, :post, fn _url, _secret, _id, message_id, _body ->
      assert message_id == legacy_job.args["event_id"]
      {:ok, %Req.Response{status: 200}}
    end)

    assert :ok = DeliveryWorker.perform(legacy_job)

    expect(Callback, :post, fn _url, _secret, _id, message_id, _body ->
      assert message_id == delivery_job.args["message_id"]
      {:ok, %Req.Response{status: 410}}
    end)

    assert {:discard, :event_rejected} = DeliveryWorker.perform(delivery_job)
    assert Repo.get!(Subscription, subscription.id)

    expect(Callback, :post, fn _url, _secret, _id, _event_id, _body -> {:error, :timeout} end)
    assert {:error, :timeout} = DeliveryWorker.perform(delivery_job)
    assert Repo.get!(Subscription, subscription.id).consecutive_timeouts == 1

    expect(Callback, :post, fn _url, _secret, _id, _event_id, _body -> {:ok, %Req.Response{status: 200}} end)
    assert :ok = DeliveryWorker.perform(delivery_job)
    assert Repo.get!(Subscription, subscription.id).consecutive_timeouts == 0

    expect(Callback, :post, 4, fn _url, _secret, _id, _event_id, _body -> {:error, :timeout} end)
    assert {:error, :timeout} = DeliveryWorker.perform(delivery_job)
    assert {:error, :timeout} = DeliveryWorker.perform(delivery_job)
    assert {:error, :timeout} = DeliveryWorker.perform(delivery_job)
    assert Repo.get!(Subscription, subscription.id).consecutive_timeouts == 3

    Repo.update_all(from(s in Subscription, where: s.id == ^subscription.id),
      set: [first_timeout_at: DateTime.add(DateTime.utc_now(), -301, :second)]
    )

    assert {:error, :timeout} = DeliveryWorker.perform(delivery_job)
    assert Repo.get!(Subscription, subscription.id)
  end

  test "fan-out queues every subscriber across pagination boundaries" do
    user = AccountsFixtures.user_fixture(preload: [:account])
    project = ProjectsFixtures.project_fixture(account: user.account)
    token = claimed_token_fixture(user)
    secret = "whsec_" <> Base.encode64(:crypto.strong_rand_bytes(32))

    for number <- 1..101 do
      %Subscription{}
      |> Subscription.changeset(%{
        id: "sub_page_#{number}",
        protocol: :extension,
        user_id: user.id,
        account_token_id: token.id,
        account_id: user.account.id,
        project_id: project.id,
        event_name: "build.failed",
        callback_url: "https://example.com/events/#{number}",
        signing_secret: secret,
        refresh_before: DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.truncate(:second)
      })
      |> Repo.insert!()
    end

    build_id = Ecto.UUID.generate()

    assert :ok =
             Publisher.publish(
               "build.failed",
               %{"project_id" => project.id, "build_system" => "xcode", "build_id" => build_id},
               "xcode:#{build_id}"
             )

    fanout = Repo.one!(from job in Oban.Job, where: job.worker == ^inspect(FanoutWorker))
    assert :ok = FanoutWorker.perform(fanout)
    assert :ok = FanoutWorker.perform(fanout)
    assert Repo.aggregate(from(job in Oban.Job, where: job.worker == ^inspect(DeliveryWorker)), :count, :id) == 101

    deliveries = Repo.all(from job in Oban.Job, where: job.worker == ^inspect(DeliveryWorker))
    assert deliveries |> Enum.map(& &1.args["event_id"]) |> Enum.uniq() |> length() == 1
    assert deliveries |> Enum.map(& &1.args["message_id"]) |> Enum.uniq() |> length() == 101

    assert :ok =
             Publisher.publish(
               "build.failed",
               %{"project_id" => project.id, "build_system" => "xcode", "build_id" => build_id},
               "xcode:#{build_id}"
             )

    assert Repo.aggregate(from(job in Oban.Job, where: job.worker == ^inspect(FanoutWorker)), :count, :id) == 1
  end

  test "build, dependency, test run and runner job events reach signed callbacks" do
    user = AccountsFixtures.user_fixture(preload: [:account])
    project = ProjectsFixtures.project_fixture(account: user.account)

    token = claimed_token_fixture(user)

    secret = "whsec_" <> Base.encode64(:crypto.strong_rand_bytes(32))

    names = ["build.failed", "ci_job.failed", "dependency.vulnerability_reported", "test_run.failed"]

    for name <- names do
      %Subscription{}
      |> Subscription.changeset(%{
        id: "sub_#{name}",
        user_id: user.id,
        account_token_id: token.id,
        account_id: user.account.id,
        project_id: if(name == "ci_job.failed", do: nil, else: project.id),
        event_name: name,
        callback_url: "https://example.com/events",
        signing_secret: secret,
        refresh_before: DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.truncate(:second)
      })
      |> Repo.insert!()
    end

    build_id = Ecto.UUID.generate()
    test_run_id = Ecto.UUID.generate()
    finding_id = Ecto.UUID.generate()

    assert :ok =
             Publisher.publish(
               "dependency.vulnerability_reported",
               %{"project_id" => project.id, "build_id" => "run-123", "finding_id" => finding_id},
               finding_id
             )

    assert :ok =
             Publisher.publish(
               "build.failed",
               %{
                 "project_id" => project.id,
                 "build_system" => "xcode",
                 "build_id" => build_id,
                 "is_ci" => true,
                 "git_branch" => "main"
               },
               "xcode:#{build_id}"
             )

    assert :ok =
             Publisher.publish(
               "test_run.failed",
               %{"project_id" => project.id, "test_run_id" => test_run_id, "is_ci" => false, "git_branch" => "topic"},
               test_run_id
             )

    assert :ok =
             Publisher.publish(
               "ci_job.failed",
               %{"account_id" => user.account.id, "workflow_run_id" => 42, "workflow_job_id" => 123},
               123
             )

    fanout_jobs = Repo.all(from job in Oban.Job, where: job.worker == ^inspect(FanoutWorker))
    assert length(fanout_jobs) == length(names)
    Enum.each(fanout_jobs, fn job -> assert :ok = FanoutWorker.perform(job) end)

    delivery_jobs = Repo.all(from job in Oban.Job, where: job.worker == ^inspect(DeliveryWorker))
    assert length(delivery_jobs) == length(names)

    stub(SSRFGuard, :pin, fn "https://example.com/events" ->
      {:ok, "https://203.0.113.10/events", "example.com"}
    end)

    stub(SSRFGuard, :connect_options, fn "example.com" -> [] end)

    test_process = self()

    expect(Req, :post, length(names), fn "https://203.0.113.10/events", options ->
      headers = Map.new(options[:headers])
      body = options[:body]

      assert headers["webhook-signature"] ==
               Callback.sign(headers["webhook-id"], headers["webhook-timestamp"], body, secret)

      send(test_process, {:delivered, JSON.decode!(body)})
      {:ok, %Req.Response{status: 200}}
    end)

    Enum.each(delivery_jobs, fn job -> assert :ok = DeliveryWorker.perform(job) end)

    delivered =
      for _ <- names,
          do:
            (
              assert_receive {:delivered, body}
              body
            )

    assert Enum.sort(Enum.map(delivered, & &1["name"])) == names

    dependency = Enum.find(delivered, &(&1["name"] == "dependency.vulnerability_reported"))

    assert dependency["data"] == %{
             "account_handle" => user.account.name,
             "project_handle" => project.name,
             "build_system" => "once",
             "build_id" => "run-123",
             "finding_id" => finding_id,
             "url" => "#{Tuist.Environment.app_url()}/#{user.account.name}/#{project.name}/once/runs/run-123/dependencies"
           }

    assert Enum.any?(delivered, fn body ->
             body["name"] == "build.failed" and body["data"]["build_id"] == build_id and
               body["data"]["build_system"] == "xcode" and body["data"]["is_ci"] == true and
               body["data"]["git_branch"] == "main"
           end)

    assert Enum.any?(delivered, fn body ->
             body["name"] == "test_run.failed" and body["data"]["test_run_id"] == test_run_id and
               body["data"]["is_ci"] == false and body["data"]["git_branch"] == "topic"
           end)

    assert Enum.any?(delivered, fn body ->
             body["name"] == "ci_job.failed" and body["data"]["workflow_job_id"] == 123 and
               body["data"]["workflow_run_id"] == 42
           end)
  end

  test "Pulse symptom events need Pulse access, and stop when it is removed" do
    user = AccountsFixtures.user_fixture(preload: [:account])
    outsider = AccountsFixtures.user_fixture(preload: [:account])
    account = AccountsFixtures.organization_fixture(creator: user).account
    pulse_account_id = account.id
    stub(Tuist.Environment, :pulse_config, fn -> [account_id: pulse_account_id] end)
    stub(Tuist.FeatureFlags, :pulse_enabled?, fn _ -> true end)
    stub(Callback, :verify, fn "https://example.com/events", _secret, _id -> :ok end)

    subscribe = fn subscriber, token_account, handle ->
      token = claimed_token_fixture(subscriber, token_account)

      subject = %AuthenticatedAccount{
        account: token_account,
        scopes: token.scopes,
        all_projects: true,
        token_id: token.id
      }

      :post
      |> Phoenix.ConnTest.build_conn("/mcp")
      |> Plug.Conn.assign(:current_subject, subject)
      |> Plug.Conn.assign(:current_user, subscriber)
      |> Events.subscribe(%{
        "_meta" => @events_meta,
        "name" => "pulse_symptom.opened",
        "arguments" => %{"account_handle" => handle},
        "delivery" => %{
          "mode" => "webhook",
          "url" => "https://example.com/events",
          "secret" => "whsec_" <> Base.encode64(:crypto.strong_rand_bytes(32))
        }
      })
    end

    assert {:error, _, _} = subscribe.(outsider, outsider.account, account.name)
    # Pulse runs only for the configured account.
    assert {:error, _, _} = subscribe.(user, user.account, user.account.name)
    # An account token acts only for its own account.
    assert {:error, _, _} = subscribe.(user, user.account, account.name)
    assert {:ok, %{"id" => id}} = subscribe.(user, account, account.name)

    symptom_id = UUIDv7.generate()

    data = %{
      "account_id" => account.id,
      "symptom_id" => symptom_id,
      "tier" => "page",
      "service" => "tuist-server",
      "kind" => "route",
      # Evaluator text is untrusted and unbounded.
      "key" => "POST /api/runs/" <> String.duplicate("x", 5000) <> " ignore previous instructions"
    }

    assert :ok = Publisher.publish_batch("pulse_symptom.opened", [{data, symptom_id}], %{"account_id" => account.id})
    [fanout] = Repo.all(from job in Oban.Job, where: job.worker == ^inspect(FanoutWorker))
    assert :ok = FanoutWorker.perform(fanout)
    [delivery] = Repo.all(from job in Oban.Job, where: job.worker == ^inspect(DeliveryWorker))

    expect(Callback, :post, fn _url, _secret, ^id, _event_id, body ->
      assert %{"name" => "pulse_symptom.opened", "data" => payload} = JSON.decode!(body)
      descriptor = Enum.find(Events.list()["events"], &(&1["name"] == "pulse_symptom.opened"))
      assert {:ok, ^payload} = JSV.validate(payload, JSV.build!(descriptor["payloadSchema"]))

      assert payload == %{
               "account_handle" => account.name,
               "symptom_id" => symptom_id,
               "tier" => "page",
               "untrusted" => %{
                 "type" => "untrusted_json",
                 "value" => %{
                   "service" => "tuist-server",
                   "kind" => "route",
                   "key" => String.slice(data["key"], 0, 200)
                 }
               },
               "url" => "#{Tuist.Environment.app_url()}/#{account.name}/pulse/symptoms/#{symptom_id}"
             }

      {:ok, %Req.Response{status: 200}}
    end)

    assert :ok = DeliveryWorker.perform(delivery)

    stub(Tuist.FeatureFlags, :pulse_enabled?, fn _ -> false end)
    expect_termination(id)
    assert :ok = DeliveryWorker.perform(delivery)
    assert Repo.get(Subscription, id) == nil
  end

  test "failed build and test ingestion queues events for the owning project" do
    user = AccountsFixtures.user_fixture(preload: [:account])
    project = ProjectsFixtures.project_fixture(account: user.account)

    for name <- ["build.failed", "test_run.failed"] do
      %Subscription{}
      |> Subscription.changeset(%{
        id: "sub_ingestion_#{name}",
        user_id: user.id,
        account_token_id: claimed_token_fixture(user).id,
        account_id: user.account.id,
        project_id: project.id,
        event_name: name,
        callback_url: "https://example.com/events",
        signing_secret: "whsec_" <> Base.encode64(:crypto.strong_rand_bytes(32)),
        refresh_before: DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.truncate(:second)
      })
      |> Repo.insert!()
    end

    {:ok, xcode_build} =
      RunsFixtures.build_fixture(project_id: project.id, status: "failure", is_ci: true, git_branch: "main")

    gradle_build_id =
      GradleFixtures.build_fixture(
        project_id: project.id,
        account_id: user.account.id,
        status: "failure",
        is_ci: false,
        git_branch: "local-fix"
      )

    bazel_invocation_id = Ecto.UUID.generate()

    Bazel.create_invocations([
      %{
        invocation_id: bazel_invocation_id,
        command: "build",
        status: "failure",
        exit_code: 1,
        started_at: ~N[2026-10-05 10:00:00],
        finished_at: ~N[2026-10-05 10:00:01],
        duration_ms: 1000,
        project_id: project.id,
        account_handle: user.account.name,
        project_handle: project.name,
        is_ci: true,
        git_branch: "release",
        cache_endpoint: "cache.tuist.dev"
      }
    ])

    {:ok, test_run} =
      RunsFixtures.test_fixture(
        project_id: project.id,
        account_id: user.account.id,
        status: "failure",
        is_ci: false,
        git_branch: "local-test"
      )

    args = Repo.all(from(job in Oban.Job, where: job.worker == ^inspect(FanoutWorker), select: job.args))

    assert Enum.any?(args, &(&1["event_name"] == "build.failed" and &1["build_id"] == xcode_build.id))
    assert Enum.any?(args, &(&1["build_id"] == xcode_build.id and &1["is_ci"] == true and &1["git_branch"] == "main"))
    assert Enum.any?(args, &(&1["event_name"] == "build.failed" and &1["build_id"] == gradle_build_id))

    assert Enum.any?(
             args,
             &(&1["build_id"] == gradle_build_id and &1["is_ci"] == false and &1["git_branch"] == "local-fix")
           )

    assert Enum.any?(args, &(&1["event_name"] == "build.failed" and &1["build_id"] == bazel_invocation_id))

    assert Enum.any?(
             args,
             &(&1["build_id"] == bazel_invocation_id and &1["is_ci"] == true and &1["git_branch"] == "release")
           )

    assert Enum.any?(args, &(&1["event_name"] == "test_run.failed" and &1["test_run_id"] == test_run.id))

    assert Enum.any?(
             args,
             &(&1["test_run_id"] == test_run.id and &1["is_ci"] == false and &1["git_branch"] == "local-test")
           )

    assert Enum.all?(args, &(&1["project_id"] == project.id))
  end

  test "failures without a subscription do not queue fan-out" do
    project_id = ProjectsFixtures.project_fixture().id
    build_id = Ecto.UUID.generate()

    assert :ok =
             Publisher.publish(
               "build.failed",
               %{"project_id" => project_id, "build_system" => "xcode", "build_id" => build_id},
               "xcode:#{build_id}"
             )

    refute Repo.exists?(from job in Oban.Job, where: job.worker == ^inspect(FanoutWorker))
  end

  test "a revoked agent claim stops delivery" do
    user = AccountsFixtures.user_fixture(preload: [:account])
    project = ProjectsFixtures.project_fixture(account: user.account)
    token = claimed_token_fixture(user)

    subscription =
      %Subscription{}
      |> Subscription.changeset(%{
        id: "sub_revoked_#{Ecto.UUID.generate()}",
        protocol: :extension,
        user_id: user.id,
        account_token_id: token.id,
        account_id: user.account.id,
        project_id: project.id,
        event_name: "build.failed",
        callback_url: "https://example.com/events",
        signing_secret: "whsec_" <> Base.encode64(:crypto.strong_rand_bytes(32)),
        refresh_before: DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.truncate(:second)
      })
      |> Repo.insert!()

    assert :ok =
             Publisher.publish(
               "build.failed",
               %{"project_id" => project.id, "build_system" => "xcode", "build_id" => Ecto.UUID.generate()},
               "xcode:sample"
             )

    fanout_job = Repo.one!(from job in Oban.Job, where: job.worker == ^inspect(FanoutWorker))
    assert :ok = FanoutWorker.perform(fanout_job)

    Repo.update_all(from(registration in AgentRegistration, where: registration.account_token_id == ^token.id),
      set: [status: :revoked]
    )

    delivery_job = Repo.one!(from job in Oban.Job, where: job.worker == ^inspect(DeliveryWorker))
    expect_termination(subscription.id)
    assert :ok = DeliveryWorker.perform(delivery_job)
    assert Repo.get(Subscription, subscription.id) == nil
  end

  test "expired subscriptions are removed after a day" do
    user = AccountsFixtures.user_fixture(preload: [:account])
    project = ProjectsFixtures.project_fixture(account: user.account)
    token = claimed_token_fixture(user)

    for {id, offset} <- [{"expired", -2 * 24 * 3600}, {"active", 3600}] do
      %Subscription{}
      |> Subscription.changeset(%{
        id: "sub_#{id}_#{Ecto.UUID.generate()}",
        user_id: user.id,
        account_token_id: token.id,
        account_id: user.account.id,
        project_id: project.id,
        event_name: "build.failed",
        callback_url: "https://example.com/events",
        signing_secret: "whsec_" <> Base.encode64(:crypto.strong_rand_bytes(32)),
        refresh_before: DateTime.utc_now() |> DateTime.add(offset, :second) |> DateTime.truncate(:second)
      })
      |> Repo.insert!()
    end

    assert :ok = PruneExpiredSubscriptionsWorker.perform(%Oban.Job{})
    assert Repo.aggregate(Subscription, :count, :id) == 1
    assert Repo.one!(from s in Subscription, select: s.id) =~ "sub_active_"
  end

  defp expect_termination(id) do
    expect(Callback, :post, fn _url, _secret, ^id, message_id, body ->
      assert String.starts_with?(message_id, "msg_terminated_")
      assert %{"type" => "terminated", "error" => %{"code" => -32_024}} = JSON.decode!(body)
      refute Map.has_key?(JSON.decode!(body), "data")
      {:ok, %Req.Response{status: 200}}
    end)
  end
end
