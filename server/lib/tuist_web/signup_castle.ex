defmodule TuistWeb.SignupCastle do
  @moduledoc """
  Filter anonymous registrations before creating a user. Report success with
  the same request token so Castle can link subsequent accounts to the device.
  """
  alias Tuist.Environment

  require Logger

  def verify(email, %{"castle-token" => token}, %{ip: ip, user_agent: agent})
      when is_binary(token) and byte_size(token) in 1..16_384 and is_binary(email) and is_binary(agent) and is_binary(ip) do
    context = %{ip: ip, headers: [["User-Agent", agent]]}
    event = %{type: "$registration", request_token: token, context: context}
    attempt = Map.merge(event, %{status: "$attempted", params: %{email: String.trim(email)}})

    case post("filter", attempt) do
      {:ok, %{"policy" => %{"action" => "allow"}}} -> {:ok, &succeeded(event, &1)}
      :unavailable -> {:ok, fn _ -> :ok end}
      _ -> {:error, :castle_failed}
    end
  end

  def verify(_, _, _), do: {:error, :castle_failed}

  defp succeeded(event, user) do
    post("risk", Map.merge(event, %{status: "$succeeded", user: %{id: to_string(user.id), email: user.email}}))
    :ok
  end

  defp post(endpoint, event) do
    case Req.post("https://api.castle.io/v1/#{endpoint}",
           auth: {:bearer, Environment.castle_api_secret()},
           json: event,
           retry: false,
           redirect: false,
           decode_body: false,
           pool_timeout: 1000,
           connect_options: [timeout: 1000],
           receive_timeout: 2000
         ) do
      {:ok, %{status: status, body: body}} when status in 200..299 ->
        JSON.decode(body)

      {:ok, %{status: status}} when status in [401, 403, 429] or status in 500..599 ->
        Logger.error("Castle #{endpoint} unavailable: HTTP #{status}")
        :unavailable

      {:ok, %{status: status}} ->
        Logger.warning("Castle #{endpoint} returned HTTP #{status}")
        :error

      {:error, _} ->
        Logger.warning("Castle #{endpoint} request failed")
        :unavailable
    end
  rescue
    # Finch raises on pool checkout timeout instead of returning a transport error.
    error in RuntimeError ->
      case error.message do
        "Finch was unable to provide a connection within the timeout" <> _ ->
          Logger.warning("Castle #{endpoint} connection pool exhausted")
          :unavailable

        _ ->
          reraise error, __STACKTRACE__
      end
  end
end
