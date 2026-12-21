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
  alias Tuist.Runners.ImageRolloutLine

  require Logger

  @config_map "tuist-runner-line-images"
  @upcoming_config_map "tuist-upcoming-runner-images"
  @held_annotation "tuist.dev/runner-image-held-lines"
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

  # Never a macOS sandbox warm pool: its VMs boot only the images the hosts
  # prepared as sandbox templates, which follow the chart's values, so a
  # line moved to another image (a rollback, `LineHolds`) would fail every
  # warm VM with WarmVMUnsupported, as bundle-26's did on 2026-12-17.
  defp line_pool?(%{"metadata" => %{"labels" => labels}}, line_key, variant) when is_map(labels) do
    (labels["tuist.dev/xcode-version"] == line_key or labels["tuist.dev/xcode-bundle"] == line_key) and
      labels["tuist.dev/runner-image-variant"] == variant and labels["tuist.dev/runner-image-candidate"] != "true" and
      labels["tuist.dev/macos-sandbox-warm"] != "true"
  end

  defp line_pool?(_pool, _line_key, _variant), do: false

  defp move(_namespace, %{"spec" => %{"image" => image}}, image), do: :ok

  defp move(namespace, %{"metadata" => %{"name" => name}} = pool, image) do
    Logger.info("[Runners.LineImages] moving #{name} from #{inspect(get_in(pool, ["spec", "image"]))} to #{image}")

    path = "/apis/tuist.dev/v1alpha1/namespaces/#{namespace}/runnerpools/#{name}"

    case Client.patch(path, [%{"op" => "replace", "path" => "/spec/image", "value" => image}], timeout: @timeout) do
      {:ok, _} ->
        Logger.info("[Runners.LineImages] moved #{name} to #{image}")
        :ok

      {:error, _} = error ->
        error
    end
  end

  @doc "Whether `line` names a line: `<xcode or bundle>.<stacked|standalone>` or `linux.<vcpus>vcpu-<gb>gb`."
  def line?(line) when is_binary(line), do: match?({:ok, _key, _variant}, split_line(line))

  @doc "The image `tuist-runner-line-images` records for `line`: `{:ok, image}`, `{:ok, nil}`, or an error."
  def image(line) when is_binary(line) do
    path = "/api/v1/namespaces/#{Environment.runners_namespace()}/configmaps/#{@config_map}"

    case Client.get(path, timeout: @timeout) do
      {:ok, %{"data" => %{} = data}} -> {:ok, data[line]}
      {:ok, _config_map} -> {:ok, nil}
      {:error, :not_found} -> {:ok, nil}
      {:error, _} = error -> error
    end
  end

  @doc """
  The `tuist-upcoming-runner-images` ConfigMap, the images tart-kubelet
  stages ahead of a switch: `{:ok, config_map}`, `{:ok, nil}` before any
  release wrote it, or an error.
  """
  def upcoming do
    case Client.get(upcoming_path(Environment.runners_namespace()), timeout: @timeout) do
      {:ok, config_map} -> {:ok, config_map}
      {:error, :not_found} -> {:ok, nil}
      {:error, _} = error -> error
    end
  end

  @doc """
  Brings `config_map`, as `upcoming/0` read it, in line with the held lines
  (`LineHolds`): `held` (`%{line => %{"image" => image, "reason" => reason}}`)
  becomes the `tuist.dev/runner-image-held-lines` annotation, and `staged`
  (`%{line => image}`) sets those lines' data keys. tart-kubelet stages a
  held line's image from the annotation over its data key, and the release
  workflow reads the annotation (`runner-image-announce.sh`,
  `runner-image-rollout-lines.sh`, `runner-image-staging-gate.sh`) so it
  neither announces nor rolls out a held line. No release write changes the
  annotation: the release's server-side apply does not own it, and the
  gate's merge patch does not name it. Writes only what differs, through a
  JSON patch.
  """
  def sync_upcoming(config_map, staged, held) when is_map(staged) and is_map(held) do
    namespace = Environment.runners_namespace()

    case config_map do
      nil when map_size(staged) == 0 and map_size(held) == 0 ->
        :ok

      nil ->
        %{
          "apiVersion" => "v1",
          "kind" => "ConfigMap",
          "metadata" => %{
            "name" => @upcoming_config_map,
            "namespace" => namespace,
            "labels" => %{"tuist.dev/upcoming-runner-images" => "true"},
            "annotations" => %{@held_annotation => JSON.encode!(held)}
          },
          "data" => staged
        }
        |> Client.apply()
        |> ok()

      config_map ->
        case upcoming_operations(config_map, staged, held) do
          [] -> :ok
          operations -> namespace |> upcoming_path() |> Client.patch(operations, timeout: @timeout) |> ok()
        end
    end
  end

  defp upcoming_path(namespace), do: "/api/v1/namespaces/#{namespace}/configmaps/#{@upcoming_config_map}"

  @doc false
  def upcoming_operations(config_map, staged, held) do
    data = config_map["data"]
    annotations = get_in(config_map, ["metadata", "annotations"])
    changed = Map.reject(staged, fn {line, image} -> is_map(data) and data[line] == image end)

    data_operations =
      cond do
        changed == %{} -> []
        not is_map(data) -> [%{"op" => "add", "path" => "/data", "value" => changed}]
        true -> Enum.map(changed, fn {line, image} -> %{"op" => "add", "path" => "/data/#{line}", "value" => image} end)
      end

    held_operations =
      cond do
        is_map(annotations) and held_annotation(annotations) == held ->
          []

        is_map(annotations) ->
          [
            %{
              "op" => "add",
              "path" => "/metadata/annotations/#{escape_pointer(@held_annotation)}",
              "value" => JSON.encode!(held)
            }
          ]

        true ->
          [%{"op" => "add", "path" => "/metadata/annotations", "value" => %{@held_annotation => JSON.encode!(held)}}]
      end

    data_operations ++ held_operations
  end

  defp held_annotation(annotations) do
    with value when is_binary(value) <- annotations[@held_annotation],
         {:ok, %{} = held} <- JSON.decode(value) do
      held
    else
      _ -> nil
    end
  end

  defp escape_pointer(segment), do: segment |> String.replace("~", "~0") |> String.replace("/", "~1")

  defp ok({:ok, _}), do: :ok
  defp ok({:error, _} = error), do: error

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

  # The images `tuist-runner-line-images` held and now holds, for every
  # line a write changes: what the chart renders those lines' pools on.
  defp audit_record(data, images) do
    for {line, image} <- images, data[line] != image do
      Logger.info("[Runners.LineImages] #{@config_map} #{line}: #{inspect(data[line])} -> #{image}")
    end

    :ok
  end

  # Applies the whole data map: a server-side apply drops keys its field
  # manager applied before and leaves out now.
  defp record(_namespace, images) when map_size(images) == 0, do: :ok

  defp record(namespace, images) do
    case Enum.find(images, fn {_line, image} -> not ImageRolloutLine.pinned_image?(image) end) do
      nil -> write(namespace, images)
      {line, _image} -> {:error, {:invalid_image, line}}
    end
  end

  defp write(namespace, images) do
    data =
      case Client.get("/api/v1/namespaces/#{namespace}/configmaps/#{@config_map}", timeout: @timeout) do
        {:ok, %{"data" => %{} = data}} -> {:ok, data}
        {:ok, _config_map} -> {:ok, %{}}
        {:error, :not_found} -> {:ok, %{}}
        {:error, _} = error -> error
      end

    with {:ok, data} <- data,
         :ok <- audit_record(data, images),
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
