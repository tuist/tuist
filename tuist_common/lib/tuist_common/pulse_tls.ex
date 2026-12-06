defmodule TuistCommon.PulseTLS do
  @moduledoc """
  TLS to the in-cluster Pulse, for the server's and registry's Pulse clients
  (`pulseTLS` in infra/helm/tuist).

  The chart sets `TUIST_PULSE_CA_CERT_PEM` only once it found the Pulse CA, so
  without it every client stays on `http://`. `TUIST_PULSE_TLS_OVERRIDE=off`,
  from the operator-owned `<release>-server-overrides` ConfigMap, sends a
  restarted pod back to `http://` without a deploy. The Pulse URLs and DSNs
  keep `http://` and move to `https://` while TLS is on, on the same
  port, which Pulse serves both on (`tls.mode` serve), with `endpoint/2`.
  """

  @doc """
  The CA certificates (DER) to verify Pulse against, or nil for plaintext.
  Takes the environment as a map.
  """
  def cacerts(env) do
    pem = Map.get(env, "TUIST_PULSE_CA_CERT_PEM")

    if pem in [nil, ""] or Map.get(env, "TUIST_PULSE_TLS_OVERRIDE") == "off" do
      nil
    else
      case for {:Certificate, der, :not_encrypted} <- :public_key.pem_decode(pem), do: der do
        [] -> raise "TUIST_PULSE_CA_CERT_PEM must hold PEM CA certificates"
        ders -> ders
      end
    end
  end

  @doc """
  The Pulse URL or DSN to use and the Mint transport options for it. While TLS
  is on, an `http://` URL becomes `https://`, verified against the Pulse CA
  only. Any other URL, such as the xcresult processors' public `https://` DSN,
  is left alone and keeps the default trust store.
  """
  def endpoint("http://" <> rest, cacerts) when is_list(cacerts),
    do: {"https://" <> rest, [verify: :verify_peer, cacerts: cacerts]}

  def endpoint(url, _cacerts), do: {url, []}
end
