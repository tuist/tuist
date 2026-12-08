defmodule TuistCommon.PulseTLSTest do
  use ExUnit.Case, async: true

  alias TuistCommon.PulseTLS

  setup_all do
    %{cert: der} = :public_key.pkix_test_root_cert(~c"pulse-test-ca", [])

    {:ok, der: der, pem: :public_key.pem_encode([{:Certificate, der, :not_encrypted}])}
  end

  describe "cacerts/1" do
    test "is nil without the CA, so clients stay on plaintext" do
      assert PulseTLS.cacerts(%{}) == nil
      assert PulseTLS.cacerts(%{"TUIST_PULSE_CA_CERT_PEM" => ""}) == nil
    end

    test "decodes the CA", %{pem: pem, der: der} do
      assert PulseTLS.cacerts(%{"TUIST_PULSE_CA_CERT_PEM" => pem}) == [der]
    end

    test "is nil when an operator reverts to plaintext", %{pem: pem} do
      assert PulseTLS.cacerts(%{
               "TUIST_PULSE_CA_CERT_PEM" => pem,
               "TUIST_PULSE_TLS_OVERRIDE" => "off"
             }) == nil
    end

    test "refuses a CA that holds no certificate" do
      assert_raise RuntimeError, fn ->
        PulseTLS.cacerts(%{"TUIST_PULSE_CA_CERT_PEM" => "not a certificate"})
      end
    end
  end

  describe "endpoint/2" do
    test "moves the in-cluster http URL to https, verified against the CA", %{der: der} do
      assert PulseTLS.endpoint(
               "http://sentry:secret@pulse.observability:4000/v1/sentry/server/1",
               [der]
             ) ==
               {"https://sentry:secret@pulse.observability:4000/v1/sentry/server/1",
                [verify: :verify_peer, cacerts: [der]]}
    end

    test "leaves the URL alone without the CA" do
      assert PulseTLS.endpoint("http://pulse.observability:4000", nil) ==
               {"http://pulse.observability:4000", []}
    end

    test "never pins the Pulse CA onto another https URL", %{der: der} do
      # The xcresult processors' public DSN keeps the default trust store.
      assert PulseTLS.endpoint(
               "https://token@tuist.dev/api/accounts/tuist/pulse/sentry/server/1",
               [der]
             ) ==
               {"https://token@tuist.dev/api/accounts/tuist/pulse/sentry/server/1", []}
    end
  end
end
