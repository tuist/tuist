defmodule TuistWeb.RateLimit.Newsletter do
  @moduledoc """
  Limits newsletter confirmation emails. Anyone can ask for one to be sent to
  any address, so both the requester and the recipient have a budget.
  """

  alias TuistWeb.RateLimit

  # A shared office address can sign up several people at once.
  def hit_requester(conn) do
    RateLimit.hit(
      "newsletter:requester:#{TuistWeb.RemoteIp.get(conn)}",
      algorithm: :token_bucket,
      refill_rate: 1 / 300,
      capacity: 10
    )
  end

  # Leaves room to ask again when the email got lost, then allows one
  # every six hours. A failed send is charged too, so the refill also bounds how
  # long an Atlas outage can lock an address out.
  def hit_recipient(email) do
    recipient_key =
      :sha256 |> :crypto.hash(email |> String.trim() |> String.downcase()) |> Base.url_encode64(padding: false)

    RateLimit.hit(
      "newsletter:recipient:#{recipient_key}",
      algorithm: :token_bucket,
      refill_rate: 1 / 21_600,
      capacity: 3
    )
  end
end
