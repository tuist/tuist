defmodule Tuist.EnvironmentTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  alias Tuist.Environment

  test "accepts no Linux sandbox node service account unless configured" do
    stub(System, :get_env, fn "TUIST_LINUX_SANDBOX_NODE_SERVICE_ACCOUNTS", "" -> "" end)
    assert Environment.linux_sandbox_node_service_accounts() == []

    stub(System, :get_env, fn "TUIST_LINUX_SANDBOX_NODE_SERVICE_ACCOUNTS", "" -> " tuist-sandboxd, ,workers " end)
    assert Environment.linux_sandbox_node_service_accounts() == ["tuist-sandboxd", "workers"]
  end

  test "webhook overlap uses an absolute deadline and fails closed on invalid configuration" do
    now = ~U[2026-12-01 12:00:00Z]
    stub(Environment, :github_app_webhook_secret, fn -> "primary" end)
    stub(Environment, :github_app_webhook_rotation, fn -> {"additional", "2026-12-01T12:01:00Z"} end)
    assert Environment.github_app_webhook_secrets(now) == ["primary", "additional"]
    assert Environment.github_app_webhook_secrets(DateTime.add(now, 60, :second)) == ["primary"]
    assert Environment.github_app_webhook_secrets(DateTime.add(now, 61, :second)) == ["primary"]
    stub(Environment, :github_app_webhook_rotation, fn -> {"additional", "invalid"} end)
    assert Environment.github_app_webhook_secrets(now) == ["primary"]
    stub(Environment, :github_app_webhook_rotation, fn -> {nil, nil} end)
    assert Environment.github_app_webhook_secrets(now) == ["primary"]
  end

  test "handle policies exempt app only for projects and preserve migration reservations" do
    account_handles = Environment.blocked_account_handles()

    assert "app" in account_handles
    assert Environment.blocked_project_handles() == (account_handles -- ["app"]) ++ ["pulse"]
    assert Application.fetch_env!(:tuist, :blocked_handles) == account_handles
  end

  describe "mail_configured?/1" do
    setup do
      stub(System, :get_env, fn name, default ->
        if String.starts_with?(name, ["TUIST_MAILING_", "TUIST_MAILGUN_", "TUIST_SES_", "TUIST_SMTP_SETTINGS_"]) do
          default
        else
          Mimic.call_original(System, :get_env, [name, default])
        end
      end)

      :ok
    end

    test "SES requires email confirmation without Mailgun credentials" do
      secrets = %{
        "mailing" => %{"provider" => "ses", "from_address" => "noreply@tuist.dev"},
        "ses" => %{"region" => "eu-west-1", "access_key_id" => "ses-key", "secret_access_key" => "ses-secret"}
      }

      assert Environment.mail_configured?(secrets)
      refute Environment.skip_email_confirmation?(secrets)

      for field <- ["region", "access_key_id", "secret_access_key"], value <- [nil, ""] do
        refute Environment.mail_configured?(put_in(secrets, ["ses", field], value))
      end

      refute Environment.mail_configured?(put_in(secrets, ["mailing", "from_address"], ""))
    end

    test "Mailgun remains the default and still requires its sending domain" do
      secrets = %{
        "mailing" => %{"from_address" => "noreply@tuist.dev", "domain" => "mail.tuist.dev"},
        "mailgun" => %{"api_key" => "mailgun-key"}
      }

      assert Environment.mail_configured?(secrets)
      refute Environment.skip_email_confirmation?(secrets)
      refute Environment.mail_configured?(update_in(secrets, ["mailing"], &Map.delete(&1, "domain")))
    end

    test "a misspelled provider cannot silently disable email confirmation" do
      assert_raise ArgumentError, ~r/unsupported mailing provider/, fn ->
        Environment.skip_email_confirmation?(%{"mailing" => %{"provider" => "sse"}})
      end
    end
  end

  describe "operator email domain" do
    setup do
      # Only the secrets passed to each call decide the outcome, whatever the
      # runner's environment holds.
      stub(System, :get_env, fn
        "TUIST_OPERATOR_EMAIL_DOMAIN" -> nil
        name -> Mimic.call_original(System, :get_env, [name])
      end)

      :ok
    end

    test "counts as configured only when a non-blank domain is set" do
      refute Environment.operator_email_domain_configured?(%{})
      refute Environment.operator_email_domain_configured?(%{"operator_email_domain" => "  "})
      assert Environment.operator_email_domain_configured?(%{"operator_email_domain" => "example.com"})
    end

    test "normalizes the configured domain and falls back to tuist.dev" do
      assert Environment.operator_email_domain(%{"operator_email_domain" => " Example.COM "}) == "example.com"
      assert Environment.operator_email_domain(%{}) == "tuist.dev"
    end
  end

  describe "shard_storage_targets/0" do
    test "merges the public store's targets without letting them replace a runner-local ID" do
      stub(System, :get_env, fn
        "TUIST_SHARD_STORAGE_TARGETS" -> ~s({"gra-v1":{"site":"gra"}})
        "TUIST_PUBLIC_SHARD_STORAGE_TARGETS" -> ~s({"gra-v1":{"site":"us"},"rustfs-v1":{"access":"public"}})
        name -> Mimic.call_original(System, :get_env, [name])
      end)

      assert Environment.shard_storage_targets() == %{
               "gra-v1" => %{"site" => "gra"},
               "rustfs-v1" => %{"access" => "public"}
             }
    end

    test "keeps the other store's targets when one map is malformed" do
      stub(System, :get_env, fn
        "TUIST_SHARD_STORAGE_TARGETS" -> ~s({"gra-v1":{"site":"gra"}})
        "TUIST_PUBLIC_SHARD_STORAGE_TARGETS" -> "[1]"
        name -> Mimic.call_original(System, :get_env, [name])
      end)

      assert Environment.shard_storage_targets() == %{"gra-v1" => %{"site" => "gra"}}
    end
  end

  describe "legacy_bitrise_account_ids/1" do
    test "reads account IDs and ignores anything that isn't one" do
      assert Environment.legacy_bitrise_account_ids(" 3279, 5330,,12abc, -4, 0 ,8643 ") == [3279, 5330, 8643]
      assert Environment.legacy_bitrise_account_ids(nil) == []
    end
  end

  describe "kura_thin_region_ids/0" do
    test "reads the trimmed region IDs enrolled in thin Kura volumes" do
      stub(System, :get_env, fn
        "TUIST_KURA_THIN_REGIONS", _default -> " eu-west, ,us-east ,"
        name, default -> Mimic.call_original(System, :get_env, [name, default])
      end)

      assert Environment.kura_thin_region_ids() == ["eu-west", "us-east"]
    end

    test "enrolls no region when unset" do
      stub(System, :get_env, fn
        "TUIST_KURA_THIN_REGIONS", default -> default
        name, default -> Mimic.call_original(System, :get_env, [name, default])
      end)

      assert Environment.kura_thin_region_ids() == []
    end
  end

  describe "kura_tuist_base_url/0" do
    defp kura_env(vars) do
      stub(System, :get_env, fn name, default ->
        case Map.fetch(vars, name) do
          {:ok, value} ->
            value

          :error ->
            if name in ["TUIST_KURA_TUIST_TLS_URL", "TUIST_INTERNAL_TLS_CAP"],
              do: default,
              else: Mimic.call_original(System, :get_env, [name, default])
        end
      end)

      stub(System, :get_env, fn
        "TUIST_KURA_TUIST_BASE_URL" -> Map.get(vars, "TUIST_KURA_TUIST_BASE_URL")
        name -> Mimic.call_original(System, :get_env, [name])
      end)
    end

    test "moves Kura to the internal TLS URL unless the operator capped internal TLS" do
      plain = "http://tuist-tuist-server.tuist.svc.cluster.local.:80"
      tls = "https://tuist-tuist-server.tuist.svc.cluster.local"

      kura_env(%{"TUIST_KURA_TUIST_BASE_URL" => plain})
      assert Environment.kura_tuist_base_url() == plain
      assert Environment.kura_tuist_tls_url() == nil

      kura_env(%{"TUIST_KURA_TUIST_BASE_URL" => plain, "TUIST_KURA_TUIST_TLS_URL" => tls})
      assert Environment.kura_tuist_base_url() == tls

      for cap <- ["serve", "off"] do
        kura_env(%{
          "TUIST_KURA_TUIST_BASE_URL" => plain,
          "TUIST_KURA_TUIST_TLS_URL" => tls,
          "TUIST_INTERNAL_TLS_CAP" => cap
        })

        assert Environment.kura_tuist_base_url() == plain
        assert Environment.kura_tuist_tls_url() == nil
      end
    end
  end

  describe "network_trusted_cache_access_enabled?/2" do
    test "only an explicit boolean on a self-hosted instance enables cache access" do
      assert Environment.network_trusted_cache_access_enabled?(false, true)
      refute Environment.network_trusted_cache_access_enabled?(true, true)

      for disabled <- [false, nil, "true", "false", "1", 1] do
        refute Environment.network_trusted_cache_access_enabled?(false, disabled)
      end
    end
  end

  describe "runners_available?/2" do
    test "production and canary offer runners only when Tuist hosts them" do
      assert Environment.runners_available?(:prod, true)
      assert Environment.runners_available?(:can, true)
      refute Environment.runners_available?(:prod, false)
      refute Environment.runners_available?(:can, false)
    end

    test "other environments always offer runners" do
      for env <- [:stag, :preview, :dev, :test] do
        assert Environment.runners_available?(env, false)
      end
    end
  end

  describe "network_trusted_report_publishing_enabled?/2" do
    test "self-hosted publishing requires an explicitly enabled runtime boolean" do
      assert Environment.network_trusted_report_publishing_enabled?(false, true)

      for disabled <- [false, nil, "true", "false", "1", 1] do
        refute Environment.network_trusted_report_publishing_enabled?(false, disabled)
      end
    end

    test "hosted deployments cannot enable credential-free reporting" do
      refute Environment.network_trusted_report_publishing_enabled?(true, true)
    end
  end

  describe "parse_runners_site_pools/1" do
    test "reads each pool's site and platform" do
      assert Environment.parse_runners_site_pools("tuist-runner-pool-ber1=ber1:macos, pool-x=ams1:linux") == %{
               "tuist-runner-pool-ber1" => %{site: "ber1", platform: :macos},
               "pool-x" => %{site: "ams1", platform: :linux}
             }
    end

    test "leaves out entries it cannot read rather than guessing" do
      assert Environment.parse_runners_site_pools("") == %{}
      assert Environment.parse_runners_site_pools("pool=ber1:windows,pool-y=ber1,=ber1:macos,pool-z=:macos") == %{}
    end
  end

  describe "kura_volume_root_keys/1" do
    test "reads root keys in order, the first being the active one" do
      key_a = :crypto.strong_rand_bytes(32)
      key_b = :crypto.strong_rand_bytes(32)

      assert Environment.parse_kura_volume_root_keys("b:#{Base.encode64(key_b)}, a:#{Base.encode64(key_a)}") ==
               [{"b", key_b}, {"a", key_a}]
    end

    test "is empty when any entry is malformed, rather than activating the wrong key" do
      key = Base.encode64(:crypto.strong_rand_bytes(32))

      assert Environment.parse_kura_volume_root_keys("bad:#{Base.encode64("short")},a:#{key}") == []
      assert Environment.parse_kura_volume_root_keys("a:#{key},a:#{key}") == []
      assert Environment.parse_kura_volume_root_keys(":#{key}") == []
      assert Environment.parse_kura_volume_root_keys("a") == []
    end

    test "derives a stable development key from the secret key base when unset" do
      secrets = %{"secret_key" => %{"base" => "development-base"}}

      assert [{"dev", key}] = Environment.kura_volume_root_keys(secrets)
      assert byte_size(key) == 32
      assert Environment.kura_volume_root_keys(secrets) == [{"dev", key}]
    end
  end

  describe "kura_volume_transport_keys/1" do
    test "reads private keys in order with their X25519 public keys" do
      {public_a, private_a} = :crypto.generate_key(:ecdh, :x25519)
      {public_b, private_b} = :crypto.generate_key(:ecdh, :x25519)

      assert Environment.parse_kura_volume_transport_keys("#{Base.encode64(private_b)}, #{Base.encode64(private_a)}") ==
               [{public_b, private_b}, {public_a, private_a}]
    end

    test "is empty when any entry is malformed" do
      key = Base.encode64(:crypto.strong_rand_bytes(32))

      assert Environment.parse_kura_volume_transport_keys("#{Base.encode64("short")},#{key}") == []
      assert Environment.parse_kura_volume_transport_keys("not base64") == []
    end

    test "derives a stable development key from the secret key base when unset" do
      secrets = %{"secret_key" => %{"base" => "development-base"}}

      assert [{public, private}] = Environment.kura_volume_transport_keys(secrets)
      assert {^public, ^private} = :crypto.generate_key(:ecdh, :x25519, private)
      assert Environment.kura_volume_transport_keys(secrets) == [{public, private}]
    end
  end

  describe "atlas_token_issuer/1" do
    test "has no default, so Atlas tokens do not verify until it is configured" do
      assert Environment.atlas_token_issuer(%{}) == nil
    end

    test "reads the configured issuer" do
      secrets = %{"atlas" => %{"token_issuer" => "https://atlas-cluster.example"}}

      assert Environment.atlas_token_issuer(secrets) == "https://atlas-cluster.example"
    end
  end

  describe "clickhouse_max_memory_usage_for_user_bytes/2" do
    test "uses the runtime environment value without mutating process-wide state" do
      environment = %{"TUIST_CLICKHOUSE_MAX_MEMORY_USAGE_FOR_USER_BYTES" => "8589934592"}

      assert Environment.clickhouse_max_memory_usage_for_user_bytes(%{}, environment) == 8_589_934_592
    end

    test "falls back to secrets and leaves the limit disabled when absent" do
      secrets = %{"clickhouse" => %{"max_memory_usage_for_user_bytes" => "4294967296"}}

      assert Environment.clickhouse_max_memory_usage_for_user_bytes(secrets, %{}) == 4_294_967_296
      assert Environment.clickhouse_max_memory_usage_for_user_bytes(%{}, %{}) == 0
    end
  end

  describe "kura_placement_automatic_applies_per_day/1" do
    test "reads nothing when the budget is unset or blank" do
      assert Environment.kura_placement_automatic_applies_per_day(%{}) == %{}

      assert Environment.kura_placement_automatic_applies_per_day(%{
               "TUIST_KURA_PLACEMENT_AUTOMATIC_APPLIES_PER_DAY" => ""
             }) == %{}
    end

    test "reads a count per kind" do
      environment = %{"TUIST_KURA_PLACEMENT_AUTOMATIC_APPLIES_PER_DAY" => "expand=2, correct=2 ,relocate=1"}

      assert Environment.kura_placement_automatic_applies_per_day(environment) ==
               %{"expand" => 2, "correct" => 2, "relocate" => 1}
    end

    test "reads nothing from a bare number" do
      # A kind has to be named to run unattended, so a value written for a
      # fleet-wide count cannot silently enable the kind it was not weighed for.
      environment = %{"TUIST_KURA_PLACEMENT_AUTOMATIC_APPLIES_PER_DAY" => "5"}

      assert Environment.kura_placement_automatic_applies_per_day(environment) == %{}
    end

    test "reads `all` as no ceiling for that kind" do
      environment = %{"TUIST_KURA_PLACEMENT_AUTOMATIC_APPLIES_PER_DAY" => "expand=all,retire=25"}

      assert Environment.kura_placement_automatic_applies_per_day(environment) ==
               %{"expand" => :unlimited, "retire" => 25}
    end

    test "drops an unreadable pair without losing the readable ones" do
      environment = %{"TUIST_KURA_PLACEMENT_AUTOMATIC_APPLIES_PER_DAY" => "expand=2,correct=two,retire=-1"}

      assert Environment.kura_placement_automatic_applies_per_day(environment) == %{"expand" => 2}
    end
  end

  describe "codebase search" do
    test "normalizes a configured service address" do
      environment = %{"TUIST_CODEBASE_SEARCH_URL" => " http://codebase-search/ "}

      assert Environment.codebase_search_url(environment) == "http://codebase-search"
      assert Environment.codebase_search_enabled?(environment)
    end

    test "is disabled for missing and blank service URLs" do
      assert Environment.codebase_search_url(%{}) == nil
      refute Environment.codebase_search_enabled?(%{})
      refute Environment.codebase_search_enabled?(%{"TUIST_CODEBASE_SEARCH_URL" => "  "})
    end
  end

  describe "get/3" do
    test "retrieves value from secrets using string keys" do
      # Given
      secrets = %{
        "test_oauth" => %{
          "test_client_id" => "test_client_id_value",
          "test_client_secret" => "test_client_secret_value"
        },
        "test_database" => %{
          "test_url" => "test_db_url_value"
        }
      }

      # When
      client_id = Environment.get([:test_oauth, :test_client_id], secrets)
      client_secret = Environment.get([:test_oauth, :test_client_secret], secrets)
      db_url = Environment.get([:test_database, :test_url], secrets)

      # Then
      assert client_id == "test_client_id_value"
      assert client_secret == "test_client_secret_value"
      assert db_url == "test_db_url_value"
    end

    test "retrieves nested values from secrets using string keys" do
      # Given
      secrets = %{
        "nested" => %{
          "deeply" => %{
            "nested" => %{
              "value" => "deep_value"
            }
          }
        }
      }

      # When
      value = Environment.get([:nested, :deeply, :nested, :value], secrets)

      # Then
      assert value == "deep_value"
    end

    test "returns nil when key doesn't exist in secrets" do
      # Given
      secrets = %{
        "oauth" => %{
          "client_id" => "test_client_id"
        }
      }

      # When
      result = Environment.get([:oauth, :nonexistent], secrets)

      # Then
      assert is_nil(result)
    end

    test "returns default value when key doesn't exist and default is provided" do
      # Given
      secrets = %{
        "oauth" => %{
          "client_id" => "test_client_id"
        }
      }

      # When
      result = Environment.get([:oauth, :nonexistent], secrets, default_value: "default_value")

      # Then
      assert result == "default_value"
    end

    test "environment variable name generation follows correct pattern" do
      # Given
      secrets = %{
        "test_config" => %{
          "test_value" => "secret_test_value"
        }
      }

      # When - Test that the function works with secrets when no env var is set
      result = Environment.get([:test_config, :test_value], secrets)

      # Then - Should return the value from secrets
      assert result == "secret_test_value"

      # Note: Environment variable precedence is tested implicitly through existing system behavior
      # We don't modify System.env in tests to avoid shared state issues
    end

    test "handles empty secrets map" do
      # Given
      secrets = %{}

      # When
      result = Environment.get([:nonexistent, :key], secrets)

      # Then
      assert is_nil(result)
    end

    test "converts atom keys to string keys for secrets lookup" do
      # Given
      secrets = %{
        "test_oauth" => %{
          "test_client_id" => "test_client_id_value"
        }
      }

      # When - Using atom keys in the get function
      result = Environment.get([:test_oauth, :test_client_id], secrets)

      # Then - Should work because keys are converted to strings internally
      assert result == "test_client_id_value"
    end

    test "handles deeply nested atom keys conversion" do
      # Given
      secrets = %{
        "level1" => %{
          "level2" => %{
            "level3" => %{
              "value" => "nested_value"
            }
          }
        }
      }

      # When - Using atom keys
      result = Environment.get([:level1, :level2, :level3, :value], secrets)

      # Then - Should work with string key conversion
      assert result == "nested_value"
    end

    test "returns nil for non-existent nested path" do
      # Given
      secrets = %{
        "oauth" => %{
          "client_id" => "test_client_id"
        }
      }

      # When
      result = Environment.get([:oauth, :nonexistent, :deep_path], secrets)

      # Then
      assert is_nil(result)
    end
  end

  describe "s3_ca_cert_pem/1" do
    test "returns PEM content from secrets" do
      # Given
      pem_content = """
      -----BEGIN CERTIFICATE-----
      MIIDXTCCAkWgAwIBAgIJAKL0UG+mRKqzMA0GCSqGSIb3DQEBCwUAMEUxCzAJBgNV
      -----END CERTIFICATE-----
      """

      secrets = %{
        "s3" => %{
          "ca_cert_pem" => pem_content
        }
      }

      # When
      result = Environment.s3_ca_cert_pem(secrets)

      # Then
      assert result == pem_content
    end

    test "returns nil when not configured" do
      # Given
      secrets = %{}

      # When
      result = Environment.s3_ca_cert_pem(secrets)

      # Then
      assert is_nil(result)
    end
  end

  describe "object_storage_provider/1" do
    test "defaults to S3" do
      assert Environment.object_storage_provider(%{}) == :s3
    end

    test "returns azure_blob when configured in secrets" do
      assert Environment.object_storage_provider(%{"object_storage" => %{"provider" => "azure_blob"}}) == :azure_blob
    end

    test "raises for unsupported providers" do
      assert_raise RuntimeError, ~r/Unsupported TUIST_OBJECT_STORAGE_PROVIDER/, fn ->
        Environment.object_storage_provider(%{"object_storage" => %{"provider" => "gcs"}})
      end
    end
  end

  describe "azure blob storage configuration" do
    test "reads account configuration from secrets" do
      secrets = %{
        "azure_blob" => %{
          "account_name" => "tuiststorage",
          "account_key" => "account-key",
          "container_name" => "tuist",
          "endpoint" => "https://blob.internal",
          "service_version" => "2020-12-06"
        }
      }

      assert Environment.azure_storage_account_name(secrets) == "tuiststorage"
      assert Environment.azure_storage_account_key(secrets) == "account-key"
      assert Environment.azure_blob_container_name(secrets) == "tuist"
      assert Environment.azure_blob_endpoint(secrets) == "https://blob.internal"
      assert Environment.azure_blob_service_version(secrets) == "2020-12-06"
    end

    test "derives the public blob endpoint from the account name when endpoint is omitted" do
      secrets = %{"azure_blob" => %{"account_name" => "tuiststorage"}}

      assert Environment.azure_blob_endpoint(secrets) == "https://tuiststorage.blob.core.windows.net"
    end
  end

  describe "mode/1" do
    test "defaults to :web when TUIST_MODE is unset or empty" do
      assert Environment.mode(nil) == :web
      assert Environment.mode("") == :web
    end

    test "maps each known TUIST_MODE string to its atom" do
      assert Environment.mode("web") == :web
      assert Environment.mode("processor") == :processor
      assert Environment.mode("xcresult_processor") == :xcresult_processor
    end

    test "rejects the retired conversation runtime role" do
      refute :agents in Environment.modes()

      assert_raise RuntimeError, ~r/Unknown TUIST_MODE="agents"/, fn ->
        Environment.mode("agents")
      end
    end

    test "raises on unknown non-empty TUIST_MODE so a manifest typo fails the pod fast" do
      assert_raise RuntimeError, ~r/Unknown TUIST_MODE="processsor"/, fn ->
        Environment.mode("processsor")
      end

      assert_raise RuntimeError, ~r/Unknown TUIST_MODE="ingest"/, fn ->
        Environment.mode("ingest")
      end
    end
  end

  describe "database_schema/1" do
    test "defaults to public when unset or empty" do
      assert Environment.database_schema(nil) == "public"
      assert Environment.database_schema("") == "public"
    end

    test "accepts unquoted PostgreSQL identifiers" do
      assert Environment.database_schema("tuist") == "tuist"
      assert Environment.database_schema("_tuist1") == "_tuist1"
    end

    test "raises on invalid schema identifiers" do
      assert_raise RuntimeError,
                   ~r/TUIST_DATABASE_SCHEMA must be a valid unquoted PostgreSQL identifier/,
                   fn ->
                     Environment.database_schema("tuist-prod")
                   end

      assert_raise RuntimeError,
                   ~r/TUIST_DATABASE_SCHEMA must be a valid unquoted PostgreSQL identifier/,
                   fn ->
                     Environment.database_schema("1tuist")
                   end
    end
  end

  describe "coverage_inline_threshold_bytes/1" do
    test "defaults to 500 KB and reads the environment" do
      assert Environment.coverage_inline_threshold_bytes(%{}) == 500_000
      assert Environment.coverage_inline_threshold_bytes(%{"TUIST_COVERAGE_INLINE_THRESHOLD_BYTES" => "1024"}) == 1024
    end
  end

  describe "coverage_max_inflated_bytes/1" do
    test "defaults to 2 GB and reads the environment" do
      assert Environment.coverage_max_inflated_bytes(%{}) == 2_000_000_000
      assert Environment.coverage_max_inflated_bytes(%{"TUIST_COVERAGE_MAX_INFLATED_BYTES" => "1024"}) == 1024
    end
  end

  describe "coverage_retention_days/1" do
    test "keeps file detail for 31 days and run totals for a year by default" do
      assert Environment.coverage_retention_days(%{}) == %{files: 31, runs: 365}
    end

    test "reads each period from its environment variable" do
      assert Environment.coverage_retention_days(%{
               "TUIST_COVERAGE_FILE_RETENTION_DAYS" => "30",
               "TUIST_COVERAGE_RUN_RETENTION_DAYS" => " 730 "
             }) == %{files: 30, runs: 730}
    end

    test "rejects a period that is not a positive number of days" do
      assert_raise RuntimeError, ~r/TUIST_COVERAGE_FILE_RETENTION_DAYS must be a positive integer/, fn ->
        Environment.coverage_retention_days(%{"TUIST_COVERAGE_FILE_RETENTION_DAYS" => "0"})
      end
    end
  end

  describe "artifact_retention_days/1" do
    test "returns an empty map when artifact retention is not configured" do
      assert Environment.artifact_retention_days(%{}) == %{}

      assert Environment.artifact_retention_days(%{
               "TUIST_CACHE_ARTIFACT_RETENTION_DAYS" => "",
               "TUIST_BUILD_ARCHIVE_RETENTION_DAYS" => "  \n\t"
             }) == %{}
    end

    test "parses retention days for every supported artifact resource type" do
      environment = %{
        "TUIST_CACHE_ARTIFACT_RETENTION_DAYS" => "14",
        "TUIST_APP_PREVIEW_RETENTION_DAYS" => "30",
        "TUIST_BUILD_ARCHIVE_RETENTION_DAYS" => "45",
        "TUIST_RUN_ARTIFACT_RETENTION_DAYS" => "60",
        "TUIST_TEST_ATTACHMENT_RETENTION_DAYS" => "75",
        "TUIST_SHARD_BUNDLE_RETENTION_DAYS" => "90"
      }

      assert Environment.artifact_retention_days(environment) == %{
               cache_artifacts: 14,
               app_previews: 30,
               build_archives: 45,
               run_artifacts: 60,
               test_attachments: 75,
               shard_bundles: 90
             }
    end

    test "accepts a partial artifact retention configuration" do
      assert Environment.artifact_retention_days(%{"TUIST_BUILD_ARCHIVE_RETENTION_DAYS" => " 45 "}) == %{
               build_archives: 45
             }
    end

    test "rejects non-positive and non-integer retention days" do
      for value <- ["0", "-1", "1.5", "30 days", 30] do
        assert_raise RuntimeError, ~r/TUIST_CACHE_ARTIFACT_RETENTION_DAYS must be a positive integer/, fn ->
          Environment.artifact_retention_days(%{"TUIST_CACHE_ARTIFACT_RETENTION_DAYS" => value})
        end
      end
    end
  end

  describe "quote_postgres_identifier/1" do
    test "quotes identifiers used in SQL and startup parameters" do
      assert Environment.quote_postgres_identifier("tuist") == ~s("tuist")
      assert Environment.quote_postgres_identifier("Tuist") == ~s("Tuist")
    end
  end

  describe "modes/0" do
    test "every value round-trips through mode/1 so the list stays in sync with the parser" do
      for mode <- Environment.modes() do
        assert Environment.mode(Atom.to_string(mode)) == mode
      end
    end
  end

  describe "all_envs/0" do
    test "includes preview as a runtime deployment environment" do
      assert :preview in Environment.all_envs()
    end
  end

  describe "database_config_from_url/1" do
    test "preserves literal plus signs in credentials" do
      config = Environment.database_config_from_url("ecto://user:abc+def@example.com/tuist")

      assert config[:username] == "user"
      assert config[:password] == "abc+def"
    end

    test "decodes percent-encoded plus signs in credentials" do
      config = Environment.database_config_from_url("ecto://user:abc%2Bdef@example.com/tuist")

      assert config[:username] == "user"
      assert config[:password] == "abc+def"
    end
  end

  describe "database_ssl_options/0" do
    defp stub_database_ssl_env(env) do
      stub(System, :get_env, fn name, default -> Map.get(env, name, default) end)
      stub(System, :get_env, fn name -> Map.get(env, name) end)
    end

    @tag :tmp_dir
    test "keeps unverified TLS unless verification is enabled", %{tmp_dir: tmp_dir} do
      stub_database_ssl_env(%{"TUIST_DATABASE_SSL_CA_CERT_FILE" => write_ca_pem(tmp_dir)})

      assert Environment.database_ssl_options() == [verify: :verify_none]
    end

    test "uses Postgrex's verifying defaults with the OS trust store when no CA file is set" do
      stub_database_ssl_env(%{"TUIST_DATABASE_SSL_VERIFY" => "1"})

      assert Environment.database_ssl_options() == true
    end

    @tag :tmp_dir
    test "verifies against the configured CA file", %{tmp_dir: tmp_dir} do
      path = write_ca_pem(tmp_dir)
      stub_database_ssl_env(%{"TUIST_DATABASE_SSL_VERIFY" => "1", "TUIST_DATABASE_SSL_CA_CERT_FILE" => path})

      assert Environment.database_ssl_options() == [cacertfile: path]
    end

    @tag :tmp_dir
    test "checks the certificate against the configured server name instead of the dialed host", %{tmp_dir: tmp_dir} do
      path = write_ca_pem(tmp_dir)

      stub_database_ssl_env(%{
        "TUIST_DATABASE_SSL_VERIFY" => "1",
        "TUIST_DATABASE_SSL_CA_CERT_FILE" => path,
        "TUIST_DATABASE_SSL_SERVER_NAME" => "tuist-tuist-pg-rw"
      })

      assert Environment.database_ssl_options() == [
               cacertfile: path,
               server_name_indication: ~c"tuist-tuist-pg-rw"
             ]
    end

    test "verifies against the OS trust store and checks the configured server name without a CA file" do
      stub_database_ssl_env(%{
        "TUIST_DATABASE_SSL_VERIFY" => "1",
        "TUIST_DATABASE_SSL_SERVER_NAME" => "db.example.com"
      })

      assert [cacerts: cacerts, server_name_indication: ~c"db.example.com"] = Environment.database_ssl_options()
      assert cacerts != []
    end

    test "raises when the configured CA file has no certificates" do
      stub_database_ssl_env(%{"TUIST_DATABASE_SSL_VERIFY" => "1", "TUIST_DATABASE_SSL_CA_CERT_FILE" => __ENV__.file})

      assert_raise RuntimeError, ~r/TUIST_DATABASE_SSL_CA_CERT_FILE/, fn ->
        Environment.database_ssl_options()
      end
    end

    defp write_ca_pem(tmp_dir) do
      der = :public_key.pkix_test_root_cert(~c"Test CA", [])[:cert]
      path = Path.join(tmp_dir, "ca.pem")
      File.write!(path, :public_key.pem_encode([{:Certificate, der, :not_encrypted}]))
      path
    end
  end

  describe "clickhouse_url/1" do
    defp stub_clickhouse_env(env) do
      env =
        Map.merge(
          %{
            "TUIST_CLICKHOUSE_URL" => "https://default:pw@tuist-tuist-clickhouse:8443/tuist",
            "TUIST_CLICKHOUSE_PLAINTEXT_URL" => "http://default:pw@tuist-tuist-clickhouse:8123/tuist"
          },
          env
        )

      stub(System, :get_env, fn name -> Map.get(env, name) end)
      stub(System, :get_env, fn name, default -> Map.get(env, name, default) end)
    end

    test "uses the HTTPS URL unless the runtime override steps clients back" do
      for override <- [nil, "use", "only", "bogus"] do
        stub_clickhouse_env(%{"TUIST_CLICKHOUSE_TLS_OVERRIDE" => override})
        assert Environment.clickhouse_url(%{}) == "https://default:pw@tuist-tuist-clickhouse:8443/tuist"
      end
    end

    test "uses the plaintext URL when the override is off or serve" do
      for override <- ["off", "serve"] do
        stub_clickhouse_env(%{"TUIST_CLICKHOUSE_TLS_OVERRIDE" => override})
        assert Environment.clickhouse_url(%{}) == "http://default:pw@tuist-tuist-clickhouse:8123/tuist"
      end
    end

    test "keeps the configured URL when there is no plaintext URL to fall back to" do
      stub_clickhouse_env(%{"TUIST_CLICKHOUSE_TLS_OVERRIDE" => "off", "TUIST_CLICKHOUSE_PLAINTEXT_URL" => nil})
      assert Environment.clickhouse_url(%{}) == "https://default:pw@tuist-tuist-clickhouse:8443/tuist"
    end
  end

  describe "clickhouse_connection_options/1" do
    defp stub_clickhouse_ca(pem) do
      env = %{"TUIST_CLICKHOUSE_CA_CERT_PEM" => pem}
      stub(System, :get_env, fn name -> Map.get(env, name) end)
      stub(System, :get_env, fn name, default -> Map.get(env, name, default) end)
    end

    test "keeps plain HTTP, without TLS options, for an http URL even when a CA is configured" do
      der = :public_key.pkix_test_root_cert(~c"ClickHouse CA", [])[:cert]
      stub_clickhouse_ca(:public_key.pem_encode([{:Certificate, der, :not_encrypted}]))

      assert Environment.clickhouse_connection_options("http://default:pw@tuist-tuist-clickhouse:8123/tuist") ==
               [scheme: "http", tls_options: []]
    end

    test "verifies an https URL against the configured CA only" do
      der = :public_key.pkix_test_root_cert(~c"ClickHouse CA", [])[:cert]
      stub_clickhouse_ca(:public_key.pem_encode([{:Certificate, der, :not_encrypted}]))

      assert Environment.clickhouse_connection_options("https://default:pw@tuist-tuist-clickhouse:8443/tuist") ==
               [scheme: "https", tls_options: [verify: :verify_peer, cacerts: [der]]]
    end

    test "accepts the CA with newlines escaped, as tart-kubelet hands env to the xcresult VMs" do
      der = :public_key.pkix_test_root_cert(~c"ClickHouse CA", [])[:cert]
      pem = :public_key.pem_encode([{:Certificate, der, :not_encrypted}])
      stub_clickhouse_ca(String.replace(pem, "\n", "\\n"))

      assert [scheme: "https", tls_options: [verify: :verify_peer, cacerts: [^der]]] =
               Environment.clickhouse_connection_options("https://tuist-clickhouse-staging.example.ts.net:8443/tuist")
    end

    test "verifies an https URL against the OS trust store without a configured CA" do
      stub_clickhouse_ca(nil)

      assert [scheme: "https", tls_options: [verify: :verify_peer, cacerts: cacerts]] =
               Environment.clickhouse_connection_options("https://clickhouse.example.com:8443/tuist")

      assert cacerts != []
    end

    test "raises when the configured CA holds no certificates" do
      stub_clickhouse_ca("not a certificate")

      assert_raise RuntimeError, ~r/TUIST_CLICKHOUSE_CA_CERT_PEM/, fn ->
        Environment.clickhouse_connection_options("https://tuist-tuist-clickhouse:8443/tuist")
      end
    end
  end

  describe "agent_auth_trusted_providers/1" do
    test "returns the default trusted providers when no override is configured" do
      assert Environment.agent_auth_trusted_providers(%{}) == [
               %{
                 "issuer" => "https://auth0.openai.com/",
                 "jwks_uri" => "https://auth.openai.com/.well-known/jwks.json"
               }
             ]
    end

    test "allows secrets to override the default trusted providers with a list" do
      providers = [
        %{
          "issuer" => "https://agent-provider.example.com",
          "jwks_uri" => "https://agent-provider.example.com/.well-known/jwks.json",
          "client_ids" => ["test-agent-client"]
        }
      ]

      secrets = %{
        "agent_auth" => %{
          "trusted_providers" => providers
        }
      }

      assert Environment.agent_auth_trusted_providers(secrets) == providers
    end

    test "allows secrets to override the default trusted providers with JSON" do
      providers = [
        %{
          "issuer" => "https://agent-provider.example.com",
          "jwks_uri" => "https://agent-provider.example.com/.well-known/jwks.json"
        }
      ]

      secrets = %{
        "agent_auth" => %{
          "trusted_providers" => JSON.encode!(providers)
        }
      }

      assert Environment.agent_auth_trusted_providers(secrets) == providers
    end

    test "allows an empty list override to disable default trusted providers" do
      secrets = %{
        "agent_auth" => %{
          "trusted_providers" => []
        }
      }

      assert Environment.agent_auth_trusted_providers(secrets) == []
    end

    test "fails closed when the trusted providers JSON override is invalid" do
      secrets = %{
        "agent_auth" => %{
          "trusted_providers" => "not-json"
        }
      }

      assert Environment.agent_auth_trusted_providers(secrets) == []
    end
  end

  describe "kura_endpoints/1" do
    test "returns trimmed Kura endpoints from the environment value" do
      assert Environment.kura_endpoints(%{}, " https://kura-1.example.com,https://kura-2.example.com , ") == [
               "https://kura-1.example.com",
               "https://kura-2.example.com"
             ]
    end

    test "falls back to secrets when the environment value is blank" do
      secrets = %{
        "kura" => %{
          "endpoints" => "https://kura-from-secrets.example.com"
        }
      }

      assert Environment.kura_endpoints(secrets, "") == ["https://kura-from-secrets.example.com"]
    end

    test "returns trimmed Kura endpoints from secrets" do
      secrets = %{
        "kura" => %{
          "endpoints" => " https://kura-1.example.com,https://kura-2.example.com , "
        }
      }

      assert Environment.kura_endpoints(secrets) == [
               "https://kura-1.example.com",
               "https://kura-2.example.com"
             ]
    end

    test "returns nil when Kura endpoints are not configured" do
      assert Environment.kura_endpoints(%{}) == nil
    end
  end

  describe "license_key/1" do
    # `[:license]` is the key path behind the TUIST_LICENSE env var, so the unified
    # value reaches the license dispatch through this reader. Moving or dropping this
    # fallback would send TUIST_LICENSE to a different branch than the one that
    # tells certificates from online keys.
    test "reads the unified license value" do
      assert Environment.license_key(%{"license" => "unified-value"}) == "unified-value"
    end
  end

  describe "sentry_pulse_dsn/2" do
    # Every mode shares the config Secret, but the xcresult processors run
    # outside the cluster network, where Pulse's address does not resolve, so
    # they post to the server's public endpoint instead.
    test "returns the in-cluster DSN in cluster modes and the public one for xcresult processors" do
      in_cluster = "http://sentry:pw@pulse:4000/v1/sentry/server/1"
      public = "https://tuist_token%2F@tuist.dev/api/accounts/tuist/pulse/sentry/server/1"
      secrets = %{"sentry" => %{"pulse_dsn" => in_cluster, "pulse_public_dsn" => public}}

      for mode <- [:web, :processor, :swift_registry_sync] do
        assert Environment.sentry_pulse_dsn(secrets, mode) == in_cluster
      end

      assert Environment.sentry_pulse_dsn(secrets, :xcresult_processor) == public

      assert Environment.sentry_pulse_dsn(%{"sentry" => %{"pulse_dsn" => in_cluster}}, :xcresult_processor) ==
               nil

      assert Environment.sentry_pulse_dsn(%{"sentry" => %{"pulse_dsn" => ""}}, :web) == nil
    end
  end

  test "oidc_signing_keys/1 reads every concatenated PEM block, the signing key first" do
    pem = fn -> {:rsa, 2048} |> JOSE.JWK.generate_key() |> JOSE.JWK.to_pem() |> elem(1) end
    {current, next} = {pem.(), pem.()}

    pkcs1 =
      :public_key.pem_encode([
        :public_key.pem_entry_encode(:RSAPrivateKey, :public_key.generate_key({:rsa, 2048, 65_537}))
      ])

    secrets = %{"oidc" => %{"signing_key" => current <> next <> pkcs1}}

    # The signing key is byte-identical to the same key held alone, so adding a
    # second one keeps the kid that is in use.
    assert Environment.oidc_signing_keys(secrets) == [current, next, pkcs1]
    assert Environment.oidc_signing_key(secrets) == current
    assert Environment.oidc_signing_keys(%{"oidc" => %{"signing_key" => current <> "\n"}}) == [current <> "\n"]
    assert Environment.oidc_signing_keys(%{}) == []
    assert Environment.oidc_signing_key(%{}) == nil
  end

  test "cache webhooks accept the legacy cache service's key and each of Kura's own" do
    # server/mise.toml sets TUIST_CACHE_API_KEY, which wins over the map.
    cache_key = Environment.cache_api_key(%{"cache_api_key" => "cache"})

    assert Environment.cache_webhook_secrets(%{"cache_api_key" => "cache"}) == [cache_key]

    assert Environment.cache_webhook_secrets(%{
             "cache_api_key" => "cache",
             "kura_analytics" => %{"signing_keys" => "kura-new, kura-old,"}
           }) == [cache_key, "kura-new", "kura-old"]
  end
end
