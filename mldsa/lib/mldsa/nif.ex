defmodule MLDSA.NIF do
  @moduledoc false

  @on_load :load_nif

  # A release boots in embedded mode, where a failing on_load aborts the
  # whole VM. A missing or broken library must not stop the server or Atlas
  # from booting, so a load failure is logged and recorded instead, the stubs
  # below stay in place, and `MLDSA` reports the library as unavailable.
  def load_nif do
    path = :mldsa |> :code.priv_dir() |> Path.join("mldsa_nif") |> String.to_charlist()

    case :erlang.load_nif(path, 0) do
      :ok ->
        :persistent_term.put({__MODULE__, :loaded}, true)

      {:error, reason} ->
        :persistent_term.put({__MODULE__, :loaded}, false)
        :logger.warning(~c"The ML-DSA NIF failed to load: ~p", [reason])
    end

    :ok
  end

  def loaded?, do: :persistent_term.get({__MODULE__, :loaded}, false)

  def keypair_from_seed(_seed), do: :erlang.nif_error(:nif_not_loaded)
  def sign_nif(_secret_key, _message, _context, _rnd), do: :erlang.nif_error(:nif_not_loaded)

  def verify_nif(_public_key, _message, _signature, _context),
    do: :erlang.nif_error(:nif_not_loaded)
end
