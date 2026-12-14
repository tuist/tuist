defmodule TuistOps.HostSSH.Certificate do
  @moduledoc """
  Signs an OpenSSH user certificate (`ssh-ed25519-cert-v01@openssh.com`,
  see OpenSSH's PROTOCOL.certkeys) for an orb's throwaway Ed25519 key.

  The CA is an unencrypted OpenSSH Ed25519 private key
  (`HOST_SSH_CA_KEY`). It lives only in tuist-ops; the macOS hosts trust
  its public half through `TrustedUserCAKeys` (macos-host-bootstrap).

  Only Ed25519 subject keys are accepted, and every certificate carries
  exactly the restrictions `sign/2` is given: one principal, a
  `source-address` critical option and the extensions listed (the caller
  passes only `permit-pty`), so it cannot forward ports or agents.
  """

  @cert_type "ssh-ed25519-cert-v01@openssh.com"
  @key_type "ssh-ed25519"
  @user_cert 1

  @doc """
  Parses one `ssh-ed25519 AAAA… [comment]` line. Returns the 32-byte
  public key, or an error for any other key type or a malformed line.
  """
  def parse_public_key(line) when is_binary(line) do
    with [@key_type, encoded | _] <- String.split(String.trim(line), ~r/\s+/, parts: 3),
         {:ok, blob} <- Base.decode64(encoded),
         {:ok, @key_type, rest} <- read_string(blob),
         {:ok, key, ""} when byte_size(key) == 32 <- read_string(rest) do
      {:ok, key}
    else
      _ -> {:error, :invalid_public_key}
    end
  end

  def parse_public_key(_line), do: {:error, :invalid_public_key}

  @doc "The `SHA256:…` fingerprint `ssh-keygen -l` prints for a key."
  def fingerprint(public_key) when byte_size(public_key) == 32 do
    digest = :crypto.hash(:sha256, public_key_blob(public_key))
    "SHA256:" <> Base.encode64(digest, padding: false)
  end

  @doc """
  Loads the CA from an OpenSSH private key file's contents. Returns
  `{:ok, {private, public}}` for an unencrypted Ed25519 key.
  """
  def load_ca(pem) when is_binary(pem) and pem != "" do
    # OpenSSH's PROTOCOL.key, unencrypted, one key.
    with [_, encoded] <-
           Regex.run(
             ~r/-----BEGIN OPENSSH PRIVATE KEY-----(.+)-----END OPENSSH PRIVATE KEY-----/s,
             pem
           ),
         {:ok, "openssh-key-v1\0" <> blob} <- Base.decode64(String.replace(encoded, ~r/\s/, "")),
         {:ok, "none", rest} <- read_string(blob),
         {:ok, "none", rest} <- read_string(rest),
         {:ok, "", <<1::unsigned-32, rest::binary>>} <- read_string(rest),
         {:ok, _public_blob, rest} <- read_string(rest),
         {:ok, <<check::binary-size(4), check::binary-size(4), section::binary>>, ""} <-
           read_string(rest),
         {:ok, @key_type, section} <- read_string(section),
         {:ok, public, section} when byte_size(public) == 32 <- read_string(section),
         {:ok, <<private::binary-size(32), public::binary-size(32)>>, _comment_and_padding} <-
           read_string(section) do
      {:ok, {private, public}}
    else
      _ -> {:error, :invalid_ca_key}
    end
  end

  def load_ca(_pem), do: {:error, :not_configured}

  @doc """
  Signs `public_key` (32 bytes) with `ca`. `opts`:

    * `:serial` (non-negative integer), `:key_id` (string)
    * `:principals` (list of strings)
    * `:valid_after` / `:valid_before` (`DateTime`)
    * `:critical_options` (map of name → value string)
    * `:extensions` (list of names, each with empty data)

  Returns the certificate as one `authorized_keys`-style line.
  """
  def sign({ca_private, ca_public}, public_key, opts) when byte_size(public_key) == 32 do
    body =
      IO.iodata_to_binary([
        string(@cert_type),
        string(:crypto.strong_rand_bytes(32)),
        string(public_key),
        <<Keyword.fetch!(opts, :serial)::unsigned-64>>,
        <<@user_cert::unsigned-32>>,
        string(Keyword.fetch!(opts, :key_id)),
        string(Enum.map(Keyword.fetch!(opts, :principals), &string/1)),
        <<DateTime.to_unix(Keyword.fetch!(opts, :valid_after))::unsigned-64>>,
        <<DateTime.to_unix(Keyword.fetch!(opts, :valid_before))::unsigned-64>>,
        string(options(Keyword.get(opts, :critical_options, %{}))),
        string(options(Map.new(Keyword.get(opts, :extensions, []), &{&1, nil}))),
        string(""),
        string(public_key_blob(ca_public))
      ])

    signature = :crypto.sign(:eddsa, :none, body, [ca_private, :ed25519])
    cert = IO.iodata_to_binary([body, string([string(@key_type), string(signature)])])
    @cert_type <> " " <> Base.encode64(cert)
  end

  # Options are sorted by name. A critical option's data is a string
  # holding the value; an extension's data is empty.
  defp options(map) do
    map
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.map(fn
      {name, nil} -> [string(name), string("")]
      {name, value} -> [string(name), string(string(value))]
    end)
  end

  defp public_key_blob(key), do: IO.iodata_to_binary([string(@key_type), string(key)])

  defp string(data) do
    data = IO.iodata_to_binary(data)
    [<<byte_size(data)::unsigned-32>>, data]
  end

  defp read_string(<<len::unsigned-32, data::binary-size(len), rest::binary>>),
    do: {:ok, data, rest}

  defp read_string(_), do: :error
end
