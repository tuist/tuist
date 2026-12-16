defmodule LuftServer.ModelRouting do
  @moduledoc """
  A person's model routing: for each route, the ChatGPT subscription that
  pays, the model and the reasoning effort. Routes are `threads`, which new
  threads snapshot when they start, and `home`, the Home briefing. Anything a
  route leaves unset follows Luft's default: the first connected ChatGPT
  subscription, `LuftServer.AISubscriptions.Inference.default_model/1` and
  low effort.

  A run never moves to another subscription: a pinned subscription that is
  disconnected fails the run rather than spending another account, and
  reasoning from one account is never replayed on another.
  """

  import Ecto.Query

  alias LuftServer.AISubscriptions
  alias LuftServer.AISubscriptions.Inference
  alias LuftServer.ModelRouting.Route
  alias LuftServer.Repo

  @routes ["threads", "home"]
  @efforts ~w(minimal low medium high xhigh)
  # The briefing runs in the background on every refresh, so it never
  # spends high reasoning.
  @home_efforts ~w(minimal low medium)
  @default_effort "low"

  def routes, do: @routes
  def default_effort, do: @default_effort

  @doc """
  What a route runs on now: `subscription_id` (nil for the first connected
  ChatGPT subscription), `model` (nil for the default) and `effort`.
  """
  def resolve(%{user_sub: user_sub}, route) when route in @routes do
    case get(user_sub, route) do
      %Route{} = saved ->
        %{
          subscription_id: saved.subscription_id,
          model: saved.model,
          effort: saved.reasoning_effort || @default_effort
        }

      nil ->
        %{subscription_id: nil, model: nil, effort: @default_effort}
    end
  rescue
    _error in [DBConnection.ConnectionError, Postgrex.Error] ->
      %{subscription_id: nil, model: nil, effort: @default_effort}
  end

  @doc """
  Every route with what it pins (nil for Auto), whether its subscription is
  still connected, and the models and efforts it can choose from, read from
  the catalog of the subscription it runs on. Also lists the connected
  ChatGPT subscriptions a route can pin.
  """
  def settings(%{user_sub: user_sub} = session) do
    with {:ok, %{connections: connections}} <- AISubscriptions.index(session) do
      subscriptions =
        for c <- connections, c["provider"] == "chatgpt" and c["connected"] do
          Map.take(c, ["id", "name", "account"])
        end

      saved = Map.new(saved(user_sub), &{&1.route, &1})
      catalogs = catalogs(user_sub, subscriptions, saved)

      {:ok,
       %{
         subscriptions: subscriptions,
         default_model: Inference.default_model(:chatgpt),
         default_effort: @default_effort,
         routes:
           Enum.map(@routes, fn route ->
             pin = saved[route]
             subscription = pin && pin.subscription_id

             %{
               "route" => route,
               "subscription_id" => subscription,
               "model" => pin && pin.model,
               "effort" => pin && pin.reasoning_effort,
               "subscription_available" =>
                 is_nil(subscription) or Enum.any?(subscriptions, &(&1["id"] == subscription)),
               "efforts" => efforts(route),
               "models" => catalogs[subscription] || []
             }
           end)
       }}
    end
  end

  # One catalog request per subscription some route runs on.
  defp catalogs(user_sub, subscriptions, saved) do
    @routes
    |> Enum.map(&(saved[&1] && saved[&1].subscription_id))
    |> Enum.uniq()
    |> Enum.filter(&(is_nil(&1) or Enum.any?(subscriptions, fn s -> s["id"] == &1 end)))
    |> Map.new(fn subscription ->
      case Inference.subscription_models(user_sub, subscription) do
        {:ok, models} -> {subscription, models}
        _ -> {subscription, []}
      end
    end)
  end

  @doc """
  Pins a route's subscription, model and effort; nil for any of them follows
  Luft's default. A pinned subscription must be one of the person's connected
  ChatGPT subscriptions, and a pinned model and effort must be in that
  subscription's catalog when it can be read.
  """
  def put(%{user_sub: user_sub} = session, route, attrs)
      when route in @routes and is_map(attrs) do
    subscription = blank(attrs["subscription_id"])
    model = blank(attrs["model"])
    effort = blank(attrs["effort"])

    with :ok <- valid_subscription(session, subscription),
         :ok <- valid_effort(route, effort),
         :ok <- valid_model(user_sub, subscription, model, effort) do
      save(user_sub, route, subscription, model, effort)
    end
  end

  def put(_session, _route, _attrs), do: {:error, :not_found}

  defp valid_subscription(_session, nil), do: :ok

  defp valid_subscription(session, id) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         {:ok, %{connections: connections}} <- AISubscriptions.index(session),
         true <-
           Enum.any?(
             connections,
             &(&1["id"] == id and &1["provider"] == "chatgpt" and &1["connected"])
           ) do
      :ok
    else
      {:error, :storage_unavailable} -> {:error, :storage_unavailable}
      _ -> {:error, :invalid_route}
    end
  end

  defp valid_effort(_route, nil), do: :ok

  defp valid_effort(route, effort),
    do: if(effort in efforts(route), do: :ok, else: {:error, :invalid_route})

  defp efforts("home"), do: @home_efforts
  defp efforts(_route), do: @efforts

  # The catalog decides when it can be read; otherwise only the format does,
  # and each run checks the model again before it is sent.
  defp valid_model(user_sub, subscription, model, effort) do
    cond do
      not (is_nil(model) or Inference.valid_model_id?(model)) ->
        {:error, :invalid_route}

      is_nil(model) and is_nil(effort) ->
        :ok

      true ->
        case Inference.subscription_models(user_sub, subscription) do
          {:ok, models} -> listed(models, model || Inference.default_model(:chatgpt), effort)
          _ -> :ok
        end
    end
  end

  defp listed(models, model, effort) do
    case Enum.find(models, &(&1["id"] == model)) do
      nil ->
        {:error, :invalid_route}

      found ->
        if is_nil(effort) or effort in found["efforts"], do: :ok, else: {:error, :invalid_route}
    end
  end

  defp save(user_sub, route, subscription, model, effort) do
    now = DateTime.utc_now(:second)

    Repo.insert_all(
      Route,
      [
        %{
          user_sub: user_sub,
          route: route,
          subscription_id: subscription,
          model: model,
          reasoning_effort: effort,
          inserted_at: now,
          updated_at: now
        }
      ],
      on_conflict: {:replace, [:subscription_id, :model, :reasoning_effort, :updated_at]},
      conflict_target: [:user_sub, :route]
    )

    :ok
  rescue
    _error in [DBConnection.ConnectionError, Postgrex.Error] -> {:error, :storage_unavailable}
  end

  defp get(user_sub, route), do: Repo.get_by(Route, user_sub: user_sub, route: route)

  defp saved(user_sub), do: Repo.all(from r in Route, where: r.user_sub == ^user_sub)

  defp blank(value) when value in [nil, ""], do: nil
  defp blank(value) when is_binary(value), do: value
  defp blank(_value), do: :invalid
end
