defmodule Tuist.Runners.LineImages do
  @moduledoc """
  The RunnerPool writes a runner image rollout makes (`ImageRollouts`), so a
  release reaches the rack without a deploy.

  A rollout opens a line's candidate pool by copying the line's own
  default-shape pool (`open_candidate/2`): same labels, fleet, shape and
  scaling, on the release's image, named `<pool>-candidate` with the
  `-candidate` dispatch label, no warm runner and no learned floor. It is
  labelled
  `tuist.dev/managed-by: server` and carries no Helm ownership, so no deploy
  adopts or deletes it; `close_candidate/1` deletes it once no job is in
  flight on it.

  A candidate keeps no warm runner and starts with none: it scales only for
  its own queued jobs, and the line's own runners take the customer jobs
  routed to it (`Catalog.claimable_fleet_names/1`), so a cold candidate makes
  no customer wait. A macOS candidate's warm runner held a rack slot through
  the day: on 2026-12-16 the three open candidates held about 3 of the 76
  slots at peak, for 57 customer jobs in the week, while the busy bundle
  pools booted cold.

  A Linux line is one shape's pool of the default Ubuntu release,
  `linux.<shape>` (`linux.4vcpu-16gb`). Its candidate scales within the
  limits `Tuist.Runners.scaling_signals_for_fleet/1` puts on it.

  The `tuist-runner-line-images` ConfigMap holds each line's image under
  `<line>` (`<xcode or bundle>.<variant>` or `linux.<shape>`), and the chart renders a line's
  pools on it (`lookup`) over the digest its values resolve. Reporting a
  release pins its lines to the images they run (`pin/1`), so a deploy that
  resolves the release's tags leaves the lines where they are. Promoting a
  line (`promote/2`) records its new image there first, then moves
  `spec.image` of every pool of the line, every shape, as a deploy would.
  The runners-controller and tart-kubelet see the same field change a deploy
  makes.
  """
  alias Tuist.Environment
  alias Tuist.Kubernetes.Client

  require Logger

  @config_map "tuist-runner-line-images"
  @candidate_suffix "-candidate"
  @timeout 15_000

  def config_map_name, do: @config_map

  @doc "Creates or updates the candidate pool `candidate_pool` on `image`."
  def open_candidate(candidate_pool, image) when is_binary(candidate_pool) and is_binary(image) do
    namespace = Environment.runners_namespace()
    line_pool = String.replace_suffix(candidate_pool, @candidate_suffix, "")

    with true <- String.ends_with?(candidate_pool, @candidate_suffix) || {:error, :not_a_candidate_pool},
         :ok <- not_terminating(namespace, candidate_pool),
         {:ok, pool} <- Client.get_runner_pool(namespace, line_pool),
         {:ok, _} <- Client.apply(candidate_manifest(pool, namespace, candidate_pool, image)) do
      :ok
    end
  end

  # A closed candidate waits on its drain finalizer before it is gone. An
  # apply to it then succeeds but changes nothing that survives, so refuse
  # it and let the rollout's next tick open the pool once it is deleted.
  defp not_terminating(namespace, candidate_pool) do
    case Client.get_runner_pool(namespace, candidate_pool) do
      {:ok, %{"metadata" => %{"deletionTimestamp" => at}}} when is_binary(at) -> {:error, :candidate_terminating}
      _ -> :ok
    end
  end

  @doc false
  def candidate_manifest(%{"metadata" => metadata, "spec" => spec}, namespace, candidate_pool, image) do
    labels =
      (metadata["labels"] || %{})
      |> Map.drop(["app.kubernetes.io/managed-by", "helm.sh/chart", "tuist.dev/macos-sandbox-template"])
      |> Map.merge(%{
        "tuist.dev/runner-pool" => candidate_pool,
        "tuist.dev/managed-by" => "server",
        "tuist.dev/runner-image-candidate" => "true"
      })

    autoscaling =
      case spec["autoscaling"] do
        %{} = autoscaling ->
          autoscaling
          |> Map.drop(["maxLearnedWarmPoolFloor", "minLearnedWarmPoolFloor"])
          |> Map.put("minWarmPoolFloor", 0)
          |> Map.put("holdRecentPeak", false)

        _ ->
          nil
      end

    spec =
      spec
      |> Map.merge(%{"image" => image, "dispatchLabel" => (spec["dispatchLabel"] || "") <> @candidate_suffix})
      |> then(&if(autoscaling, do: Map.put(&1, "autoscaling", autoscaling), else: &1))
      |> Map.put("replicas", 0)

    %{
      "apiVersion" => "tuist.dev/v1alpha1",
      "kind" => "RunnerPool",
      "metadata" => %{"name" => candidate_pool, "namespace" => namespace, "labels" => labels},
      "spec" => spec
    }
  end

  @doc "Deletes the candidate pool; an already deleted one is fine."
  def close_candidate(candidate_pool) when is_binary(candidate_pool) do
    path = "/apis/tuist.dev/v1alpha1/namespaces/#{Environment.runners_namespace()}/runnerpools/#{candidate_pool}"

    case Client.delete(path) do
      :ok -> :ok
      {:error, :not_found} -> :ok
      {:error, _} = error -> error
    end
  end

  @doc """
  Moves every pool of `line` (`<xcode or bundle>.<variant>` or
  `linux.<shape>`) to `image`, after recording it for the chart.
  """
  def promote(line, image) when is_binary(line) and is_binary(image) do
    namespace = Environment.runners_namespace()

    with {:ok, line_key, variant} <- split_line(line),
         :ok <- record(namespace, %{line => image}),
         {:ok, pools} <- Client.list_runner_pools(namespace) do
      pools
      |> Enum.filter(&line_pool?(&1, line_key, variant))
      |> Enum.reduce_while(:ok, fn pool, :ok ->
        case move(namespace, pool, image) do
          :ok -> {:cont, :ok}
          {:error, _} = error -> {:halt, error}
        end
      end)
    end
  end

  defp split_line("linux." <> shape = line) do
    if Regex.match?(~r/\A[0-9]+vcpu-[0-9]+gb\z/, shape), do: {:ok, shape, :linux}, else: {:error, {:invalid_line, line}}
  end

  defp split_line(line) do
    case line |> String.split(".") |> Enum.split(-1) do
      {[_ | _] = key, [variant]} when variant in ["stacked", "standalone"] -> {:ok, Enum.join(key, "."), variant}
      _ -> {:error, {:invalid_line, line}}
    end
  end

  # The default Ubuntu release's pool of the shape; not its account-image pool.
  defp line_pool?(%{"metadata" => %{"labels" => labels}, "spec" => %{"os" => "linux"} = spec}, shape, :linux)
       when is_map(labels) do
    labels["tuist.dev/shape"] == shape and labels["tuist.dev/os-default"] == "true" and spec["imagePool"] != true and
      labels["tuist.dev/runner-image-candidate"] != "true"
  end

  defp line_pool?(_pool, _shape, :linux), do: false

  defp line_pool?(%{"metadata" => %{"labels" => labels}}, line_key, variant) when is_map(labels) do
    (labels["tuist.dev/xcode-version"] == line_key or labels["tuist.dev/xcode-bundle"] == line_key) and
      labels["tuist.dev/runner-image-variant"] == variant and labels["tuist.dev/runner-image-candidate"] != "true"
  end

  defp line_pool?(_pool, _line_key, _variant), do: false

  defp move(_namespace, %{"spec" => %{"image" => image}}, image), do: :ok

  defp move(namespace, %{"metadata" => %{"name" => name}}, image) do
    path = "/apis/tuist.dev/v1alpha1/namespaces/#{namespace}/runnerpools/#{name}"

    case Client.patch(path, [%{"op" => "replace", "path" => "/spec/image", "value" => image}], timeout: @timeout) do
      {:ok, _} ->
        Logger.info("[Runners.LineImages] moved #{name} to #{image}")
        :ok

      {:error, _} = error ->
        error
    end
  end

  @doc """
  Records `images` (`%{line => image}`) as the lines' images, so the chart
  renders them until a rollout promotes the next one.
  """
  def pin(images) when is_map(images) do
    with {:ok, _} <- images |> Map.keys() |> Enum.find_value({:ok, nil}, &invalid_line/1) do
      record(Environment.runners_namespace(), images)
    end
  end

  defp invalid_line(line) do
    case split_line(line) do
      {:ok, _key, _variant} -> nil
      error -> error
    end
  end

  # Applies the whole data map: a server-side apply drops keys its field
  # manager applied before and leaves out now.
  defp record(_namespace, images) when map_size(images) == 0, do: :ok

  defp record(namespace, images) do
    data =
      case Client.get("/api/v1/namespaces/#{namespace}/configmaps/#{@config_map}", timeout: @timeout) do
        {:ok, %{"data" => %{} = data}} -> {:ok, data}
        {:ok, _config_map} -> {:ok, %{}}
        {:error, :not_found} -> {:ok, %{}}
        {:error, _} = error -> error
      end

    with {:ok, data} <- data,
         {:ok, _} <-
           Client.apply(%{
             "apiVersion" => "v1",
             "kind" => "ConfigMap",
             "metadata" => %{
               "name" => @config_map,
               "namespace" => namespace,
               "labels" => %{"tuist.dev/managed-by" => "server"}
             },
             "data" => Map.merge(data, images)
           }) do
      :ok
    end
  end
end
