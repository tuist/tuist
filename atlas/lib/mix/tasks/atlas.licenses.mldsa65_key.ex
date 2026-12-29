defmodule Mix.Tasks.Atlas.Licenses.Mldsa65Key do
  @shortdoc "Generates or pins the ML-DSA-65 key that co-signs air-gapped licenses"

  @moduledoc """
  Pins the ML-DSA-65 public key that Atlas signs air-gapped license files
  with and Tuist servers verify them against. It writes the key, in
  lowercase hex, to `atlas/priv/licenses/mldsa65_verify_key.hex` and
  `server/priv/license/atlas_mldsa65_verify_key.hex`.

      mix atlas.licenses.mldsa65_key --generate SEED_FILE
      mix atlas.licenses.mldsa65_key --from-seed SEED_FILE

  `--generate` writes a new Base64 seed to `SEED_FILE` (mode 600, never an
  existing file) and pins its public key. Store the seed in 1Password as
  `atlas-license-mldsa65-signing-key` and delete the file. `--from-seed`
  pins the public key of an existing seed, such as one read from 1Password
  with `op read ... > SEED_FILE`. Neither prints the seed.

  See `server/docs/license-signatures.md`.
  """

  use Mix.Task

  @key_files ["atlas/priv/licenses/mldsa65_verify_key.hex", "server/priv/license/atlas_mldsa65_verify_key.hex"]

  @impl Mix.Task
  def run(args) do
    seed =
      case OptionParser.parse!(args, strict: [generate: :string, from_seed: :string]) do
        {[generate: path], []} -> generate(path)
        {[from_seed: path], []} -> read_seed(path)
        _other -> Mix.raise("Expected --generate SEED_FILE or --from-seed SEED_FILE")
      end

    {:ok, public_key} = MLDSA.public_key(seed)
    hex = Base.encode16(public_key, case: :lower)
    root = Path.expand("../../../..", __DIR__)

    for file <- @key_files do
      File.write!(Path.join(root, file), hex <> "\n")
      Mix.shell().info("Pinned #{file}")
    end

    Mix.shell().info("Public key SHA-256: #{:sha256 |> :crypto.hash(public_key) |> Base.encode16(case: :lower)}")
  end

  defp generate(path) do
    seed = MLDSA.generate_seed()

    case File.open(path, [:write, :exclusive]) do
      {:ok, file} ->
        File.chmod!(path, 0o600)
        IO.binwrite(file, Base.encode64(seed))
        File.close(file)
        Mix.shell().info("Wrote a new seed to #{path}")
        seed

      {:error, reason} ->
        Mix.raise("Could not create #{path}: #{:file.format_error(reason)}")
    end
  end

  defp read_seed(path) do
    with {:ok, contents} <- File.read(path),
         {:ok, seed} when byte_size(seed) == 32 <- contents |> String.trim() |> Base.decode64() do
      seed
    else
      _other -> Mix.raise("#{path} must hold a Base64 32-byte ML-DSA-65 seed")
    end
  end
end
