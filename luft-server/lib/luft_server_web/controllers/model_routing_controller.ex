defmodule LuftServerWeb.ModelRoutingController do
  @moduledoc """
  The person's model routing (`LuftServer.ModelRouting`). A change goes out on
  their `ai_subscriptions` channel, so their other devices reload it, as they
  do when a subscription it pins is connected or disconnected.
  """
  use LuftServerWeb, :controller

  alias LuftServer.AISubscriptions
  alias LuftServer.ModelRouting

  plug LuftServerWeb.Plugs.RequireLuftAccess

  def index(conn, _params) do
    case ModelRouting.settings(conn.assigns.session) do
      {:ok, settings} -> json(conn, settings)
      {:error, reason} -> error(conn, reason)
    end
  end

  def update(conn, %{"route" => route} = params) do
    attrs = Map.take(params, ["subscription_id", "model", "effort"])

    with :ok <- ModelRouting.put(conn.assigns.session, route, attrs),
         {:ok, settings} <- ModelRouting.settings(conn.assigns.session) do
      AISubscriptions.broadcast(conn.assigns.session)
      json(conn, settings)
    else
      {:error, reason} -> error(conn, reason)
    end
  end

  defp error(conn, :not_found),
    do: conn |> put_status(:not_found) |> json(%{message: "Not found."})

  defp error(conn, :invalid_route),
    do:
      conn
      |> put_status(:unprocessable_entity)
      |> json(%{message: "That subscription can't run this model or effort."})

  defp error(conn, _reason),
    do:
      conn
      |> put_status(:service_unavailable)
      |> json(%{message: "Model routing could not be saved. Try again."})
end
