defmodule TuistWeb.RateLimit.Auth do
  @moduledoc false

  alias TuistWeb.RateLimit

  def hit(conn) do
    key = "auth:#{TuistWeb.RemoteIp.get(conn)}"
    bucket_size = Tuist.Environment.auth_rate_limit_bucket_size()

    RateLimit.hit(
      key,
      algorithm: :token_bucket,
      refill_rate: 1 / 60,
      capacity: bucket_size
    )
  end

  @doc """
  Limits a signed-in user's attempts to confirm it's them, wherever the
  attempts come from, so a stolen session cookie can't be used to guess the
  password from many addresses.
  """
  def hit_user(user_id) do
    RateLimit.hit(
      "auth:reauthenticate:#{user_id}",
      algorithm: :token_bucket,
      refill_rate: 1 / 60,
      capacity: 10
    )
  end
end
