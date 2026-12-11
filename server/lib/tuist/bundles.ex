defmodule Tuist.Bundles do
  @moduledoc """
  The Bundles context.
  """

  import Ecto.Query

  alias Tuist.Accounts
  alias Tuist.Bundles.Artifact
  alias Tuist.Bundles.Bundle
  alias Tuist.Bundles.BundleSizeApproval
  alias Tuist.Bundles.BundleSizeApprover
  alias Tuist.Bundles.BundleThreshold
  alias Tuist.ClickHouseFlop
  alias Tuist.ClickHouseRepo
  alias Tuist.IngestRepo
  alias Tuist.Projects.Project
  alias Tuist.Repo
  alias Tuist.VCS

  require Logger

  @doc """
  Creates a bundle with associated artifacts.

  Both the bundle row and its artifacts are written to ClickHouse. The
  artifacts insert happens first so a transient ClickHouse outage on
  either step surfaces before we report success and we never end up with
  a bundle row that has no artifacts.

  The returned `%Bundle{}` is materialized from the validated changeset
  rather than read back from ClickHouse: CH Cloud doesn't guarantee
  read-your-writes across separate connection pools (writes go through
  `IngestRepo`, reads through `ClickHouseRepo`), so a SELECT immediately
  after the INSERT could land on a replica that hasn't seen the new
  part yet and return `nil`.

  Returns `{:ok, bundle}` on success or `{:error, changeset}` if the
  input fails validation (invalid `type`, `supported_platforms`, or
  missing required fields).
  """
  def create_bundle(attrs, opts \\ []) do
    {artifacts, bundle_attrs} = Map.pop(attrs, :artifacts, [])
    bundle_id = Map.fetch!(attrs, :id)
    preload = Keyword.get(opts, :preload, [])

    # Truncate to seconds to match the precision PG `:utc_datetime` stored
    # before the CH cutover, so callers that compare against
    # second-truncated values (e.g. the dashboard date picker) keep
    # matching freshly-created bundles.
    timestamp = bundle_attrs |> Map.get(:inserted_at) |> truncate_timestamp()

    changeset =
      bundle_attrs
      |> Map.merge(%{inserted_at: timestamp, updated_at: timestamp})
      |> then(&Bundle.create_changeset(%Bundle{}, &1))

    if changeset.valid? do
      artifacts
      |> flatten_artifacts(bundle_id, nil, timestamp)
      |> insert_artifacts_to_clickhouse()

      IngestRepo.insert_all(Bundle, [bundle_row_from_changeset(changeset)])

      bundle =
        changeset
        |> Ecto.Changeset.apply_changes()
        |> Ecto.put_meta(state: :loaded)
        |> decode_bundle()
        |> Repo.preload(preload)

      {:ok, bundle}
    else
      {:error, changeset}
    end
  end

  defp bundle_row_from_changeset(changeset) do
    changeset
    |> Ecto.Changeset.apply_changes()
    |> Map.from_struct()
    |> Map.drop([:__meta__, :project, :uploaded_by_account, :artifacts])
  end

  defp insert_artifacts_to_clickhouse([]), do: :ok

  defp insert_artifacts_to_clickhouse(flattened) do
    IngestRepo.insert_all(Artifact, flattened)
    :ok
  end

  defp truncate_timestamp(nil), do: truncate_timestamp(DateTime.utc_now())

  defp truncate_timestamp(%DateTime{} = dt) do
    dt |> DateTime.truncate(:second) |> DateTime.to_naive() |> bump_usec_precision()
  end

  defp truncate_timestamp(%NaiveDateTime{} = ndt) do
    ndt |> NaiveDateTime.truncate(:second) |> bump_usec_precision()
  end

  defp bump_usec_precision(%NaiveDateTime{microsecond: {value, _}} = ndt) do
    %{ndt | microsecond: {value, 6}}
  end

  # ClickHouse stores enum-shaped fields as strings and timestamps as
  # `DateTime64(6)` (read back as `NaiveDateTime`); the rest of the
  # codebase works with atoms and `DateTime`, so normalize at every
  # read boundary that returns a `%Bundle{}` struct.
  defp decode_bundle(nil), do: nil

  defp decode_bundle(%Bundle{} = bundle) do
    %{
      bundle
      | type: decode_type(bundle.type),
        supported_platforms: decode_platforms(bundle.supported_platforms),
        inserted_at: from_naive_usec(bundle.inserted_at),
        updated_at: from_naive_usec(bundle.updated_at)
    }
  end

  # Decode through the known `Bundle.types/0` set instead of calling
  # `String.to_existing_atom/1` blindly: a malformed backfill, manual
  # repair, or future enum mismatch would otherwise raise
  # `ArgumentError` at the read boundary and turn dashboard / API
  # bundle reads into 500s. Unknown values are dropped (logged so
  # they're traceable) and the field falls back to `nil`, which the
  # consumer code already handles via the catch-all `format_bundle_type/1`
  # clause.
  defp decode_type(nil), do: nil

  defp decode_type(value) do
    case lookup_known_atom(value, Bundle.types()) do
      {:ok, atom} ->
        atom

      :error ->
        Logger.warning("Discarding unknown bundle type value from ClickHouse: #{inspect(value)}")
        nil
    end
  end

  # Same protection as `decode_type/1`, but for the
  # `Array(LowCardinality(String))` column. Unknown entries are
  # filtered out so a single stray string doesn't take the whole bundle
  # down on read.
  defp decode_platforms(nil), do: []

  defp decode_platforms(values) when is_list(values) do
    known = Bundle.supported_platforms()

    Enum.flat_map(values, fn value ->
      case lookup_known_atom(value, known) do
        {:ok, atom} ->
          [atom]

        :error ->
          Logger.warning("Discarding unknown bundle supported_platforms value from ClickHouse: #{inspect(value)}")

          []
      end
    end)
  end

  defp lookup_known_atom(value, known) when is_atom(value) do
    if value in known, do: {:ok, value}, else: :error
  end

  defp lookup_known_atom(value, known) when is_binary(value) do
    Enum.find_value(known, :error, fn atom ->
      if Atom.to_string(atom) == value, do: {:ok, atom}
    end)
  end

  # Drop the microsecond precision the CH `DateTime64(6)` column carries
  # so the API response renders as `2026-05-06T11:12:36Z` rather than
  # `2026-05-06T11:12:36.000000Z`. The Swift CLI decodes `inserted_at`
  # with `ISO8601DateFormatter` configured for `.withInternetDateTime`,
  # which rejects fractional seconds and turned every `createBundle`
  # response into a client-side decoding error after the CH cutover.
  # The pre-CH PG column was `:utc_datetime` (second precision), so
  # truncating here also restores the historical wire format.
  defp from_naive_usec(nil), do: nil
  defp from_naive_usec(%DateTime{} = dt), do: DateTime.truncate(dt, :second)

  defp from_naive_usec(%NaiveDateTime{} = ndt) do
    ndt |> DateTime.from_naive!("Etc/UTC") |> DateTime.truncate(:second)
  end

  defp decode_bundles(bundles) when is_list(bundles), do: Enum.map(bundles, &decode_bundle/1)

  @doc """
  Gets a single bundle.
  """
  def get_bundle(id, opts \\ []) do
    preload = opts |> Keyword.get(:preload, []) |> drop_artifacts_preload()
    project_id = Keyword.get(opts, :project_id)

    query =
      then(
        from(b in Bundle, where: b.id == type(^id, Ecto.UUID)),
        &if(is_nil(project_id), do: &1, else: where(&1, [b], b.project_id == ^project_id))
      )

    case ClickHouseRepo.one(query) do
      nil ->
        {:error, :not_found}

      bundle ->
        bundle = bundle |> decode_bundle() |> Repo.preload(preload)
        {:ok, %{bundle | artifacts: bundle_artifacts(bundle)}}
    end
  end

  # `:artifacts` is loaded from ClickHouse via `bundle_artifacts/1`, so
  # strip it from the preload list to avoid `Repo.preload` issuing a
  # Postgres query against the (no-longer-existing) PG `artifacts` table.
  defp drop_artifacts_preload(:artifacts), do: []
  defp drop_artifacts_preload({:artifacts, _}), do: []

  defp drop_artifacts_preload(preload) when is_list(preload) do
    Enum.reject(preload, fn
      :artifacts -> true
      {:artifacts, _} -> true
      _ -> false
    end)
  end

  defp drop_artifacts_preload(other), do: other

  def get_bundle_artifact_tree(bundle_id) do
    from(a in Artifact,
      where: a.bundle_id == type(^bundle_id, Ecto.UUID),
      order_by: [asc: a.path]
    )
    |> ClickHouseRepo.all()
    |> Enum.map(&decode_artifact_type/1)
  end

  # Same `String.to_existing_atom/1` protection as `decode_type/1` /
  # `decode_platforms/1`: an unknown `artifact_type` string in CH falls
  # back to `:unknown` (already a member of `Artifact.artifact_types/0`)
  # so a stray value can't 500 the bundle detail view.
  defp decode_artifact_type(%{artifact_type: type} = artifact) when is_binary(type) do
    case lookup_known_atom(type, Artifact.artifact_types()) do
      {:ok, atom} ->
        %{artifact | artifact_type: atom}

      :error ->
        Logger.warning("Discarding unknown artifact type value from ClickHouse: #{inspect(type)}")
        %{artifact | artifact_type: :unknown}
    end
  end

  defp decode_artifact_type(artifact), do: artifact

  defp bundle_artifacts(%Bundle{id: id}) do
    all_artifacts =
      from(a in Artifact,
        where: a.bundle_id == type(^id, Ecto.UUID),
        select: %{
          id: a.id,
          artifact_type: a.artifact_type,
          path: a.path,
          size: a.size,
          shasum: a.shasum,
          artifact_id: a.artifact_id
        }
      )
      |> ClickHouseRepo.all()
      |> Enum.map(&decode_artifact_type/1)

    # Filter top-level artifacts (those with no parent)
    top_level_artifacts =
      Enum.filter(all_artifacts, fn artifact -> is_nil(artifact.artifact_id) end)

    # Group child artifacts by their parent ID for efficient lookup
    artifacts_by_parent =
      all_artifacts
      |> Enum.filter(fn artifact -> !is_nil(artifact.artifact_id) end)
      |> Enum.group_by(fn artifact -> artifact.artifact_id end)

    # Build the tree structure in memory
    build_nested_structure(top_level_artifacts, artifacts_by_parent)
  end

  defp build_nested_structure(top_level_artifacts, artifacts_by_parent) do
    # Create a map of all artifacts for quick lookup
    all_artifacts = top_level_artifacts ++ List.flatten(Map.values(artifacts_by_parent))
    artifacts_by_id = Map.new(all_artifacts, &{&1.id, &1})

    # Recursive function to build the tree
    build_tree = fn
      build_tree, parent_id ->
        # Get direct children of this parent
        children =
          artifacts_by_parent
          |> Map.get(parent_id, [])
          |> Enum.map(fn child -> Map.put(child, :children, []) end)

        parent = Map.get(artifacts_by_id, parent_id)

        children_total_size = Enum.reduce(children, 0, fn child, sum -> sum + child.size end)

        children =
          if !Enum.empty?(children) && children_total_size < parent.size do
            missing_size = parent.size - children_total_size

            unknown_child = %{
              id: UUIDv7.generate(),
              size: missing_size,
              path: parent.path <> "/Unknown",
              children: [],
              artifact_type: :unknown,
              shasum: UUIDv7.generate(),
              artifact_id: parent.id
            }

            [unknown_child | children]
          else
            children
          end

        children = map_artifacts_with_collapsed(children)

        # Recursively process each child
        Enum.map(children, fn child ->
          child_children = build_tree.(build_tree, child.id)
          Map.put(child, :children, child_children)
        end)
    end

    # Process each top-level artifact
    top_level_artifacts
    |> map_artifacts_with_collapsed()
    |> Enum.map(fn artifact ->
      children = build_tree.(build_tree, artifact.id)
      Map.put(artifact, :children, children)
    end)
  end

  defp map_artifacts_with_collapsed(artifacts) do
    artifacts
    |> Enum.sort_by(&(-&1.size))
    |> Enum.with_index()
    |> Enum.map(fn {artifact, index} ->
      Map.put(artifact, :collapsed?, index >= 50)
    end)
  end

  def install_size_deviation(%Bundle{} = bundle) do
    project = Repo.preload(bundle, :project).project
    install_size_deviation(bundle, last_project_bundle(project, git_branch: project.default_branch, bundle: bundle))
  end

  def install_size_deviation(%Bundle{}, nil), do: 0.0

  def install_size_deviation(%Bundle{} = bundle, %Bundle{} = last_bundle) do
    bundle.install_size / last_bundle.install_size - 1
  end

  def distinct_project_app_bundles(%Project{} = project) do
    # ClickHouse runs `DISTINCT` before `ORDER BY`, so the
    # PostgreSQL-style `distinct(b.name) |> order_by(desc: inserted_at)`
    # pattern would deduplicate against an unordered scan and pick an
    # arbitrary row per name. Fetch the rows ordered by `inserted_at`
    # first and dedup in Elixir, which keeps the first (newest)
    # occurrence per name. Bounded by "one project's bundles in the
    # last 365 days" so the result set stays small in practice.
    from(b in Bundle)
    |> where([b], b.project_id == ^project.id)
    |> where([b], b.inserted_at > ^DateTime.add(DateTime.utc_now(), -365, :day))
    |> order_by([b], desc: b.inserted_at)
    |> ClickHouseRepo.all()
    |> decode_bundles()
    |> Enum.uniq_by(& &1.name)
  end

  def project_app_bundle_options(%Project{} = project) do
    from(b in Bundle,
      where: b.project_id == ^project.id,
      where: b.inserted_at > ^DateTime.add(DateTime.utc_now(), -365, :day),
      group_by: b.name,
      order_by: [desc: max(b.inserted_at), asc: b.name],
      limit: 50,
      select: %{
        name: b.name,
        supported_platforms: fragment("argMax(?, ?)", b.supported_platforms, b.inserted_at)
      }
    )
    |> ClickHouseRepo.all()
    |> Enum.map(fn app -> %{app | supported_platforms: decode_platforms(app.supported_platforms)} end)
  end

  def project_bundle_tags(%Project{} = project, search \\ "") do
    tags =
      from(b in Bundle,
        where: b.project_id == ^project.id,
        where: b.inserted_at > ^DateTime.add(DateTime.utc_now(), -365, :day),
        select: %{tag: fragment("arrayJoin(?)", b.custom_tags)}
      )

    ClickHouseRepo.all(
      from(t in subquery(tags),
        where: fragment("positionCaseInsensitiveUTF8(?, ?) > 0", t.tag, ^search),
        select: t.tag,
        distinct: true,
        order_by: t.tag,
        limit: 1000
      )
    )
  end

  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  def last_project_bundle(%Project{} = project, opts \\ []) do
    query = where(from(b in Bundle), [b], b.project_id == ^project.id)

    bundle = Keyword.get(opts, :bundle)

    query =
      if is_nil(bundle) do
        query
      else
        where(
          query,
          [b],
          b.id != type(^bundle.id, Ecto.UUID) and b.app_bundle_id == ^bundle.app_bundle_id and
            b.inserted_at < ^bundle.inserted_at
        )
      end

    name = Keyword.get(opts, :name)

    query =
      if is_nil(name) do
        query
      else
        where(query, [b], b.name == ^name)
      end

    tag = Keyword.get(opts, :tag)

    query =
      if is_nil(tag) do
        query
      else
        where(query, [b], fragment("has(?, ?)", b.custom_tags, ^tag))
      end

    inserted_before = Keyword.get(opts, :inserted_before)

    query =
      if is_nil(inserted_before) do
        query
      else
        where(query, [b], b.inserted_at < ^inserted_before)
      end

    period = Keyword.get(opts, :period)

    query =
      case period do
        {from, to} -> where(query, [b], b.inserted_at >= ^from and b.inserted_at <= ^to)
        _ -> query
      end

    query =
      case Keyword.get(opts, :supported_platforms) do
        platforms when is_list(platforms) and platforms != [] ->
          where(query, [b], fragment("hasAny(?, ?)", b.supported_platforms, ^Enum.map(platforms, &to_string/1)))

        _ ->
          query
      end

    git_branch = Keyword.get(opts, :git_branch)
    type = Keyword.get(opts, :type)

    fallback = Keyword.get(opts, :fallback, true)

    last_bundle =
      query
      |> then(&if(is_nil(git_branch), do: &1, else: where(&1, [b], b.git_branch == ^git_branch)))
      |> then(&if(is_nil(type), do: &1, else: where(&1, [b], b.type == ^to_string(type))))
      |> order_by([b], desc: b.inserted_at)
      |> limit(1)
      |> ClickHouseRepo.one()
      |> decode_bundle()

    if is_nil(last_bundle) && fallback do
      query
      |> then(&if(is_nil(type), do: &1, else: where(&1, [b], b.type == ^to_string(type))))
      |> order_by([b], desc: b.inserted_at)
      |> limit(1)
      |> ClickHouseRepo.one()
      |> decode_bundle()
    else
      last_bundle
    end
  end

  def list_bundles(attrs, opts \\ []) do
    preload = Keyword.get(opts, :preload, [])

    {bundles, meta} = ClickHouseFlop.validate_and_run!(Bundle, attrs, for: Bundle)
    bundles = bundles |> decode_bundles() |> Repo.preload(preload)
    {bundles, meta}
  end

  def project_bundle_install_size_analytics(%Project{} = project, opts \\ []) do
    start_datetime = Keyword.get(opts, :start_datetime, DateTime.add(DateTime.utc_now(), -30, :day))
    end_datetime = Keyword.get(opts, :end_datetime, DateTime.utc_now())
    date_period = date_period(start_datetime: start_datetime, end_datetime: end_datetime)
    # Group bundles by date
    bundle_install_sizes =
      project
      |> project_bundles_by_date(opts)
      |> Enum.map(fn {date, bundles} ->
        # Find the latest bundle for each day
        latest_bundle =
          bundles
          |> Enum.sort_by(fn bundle -> bundle.inserted_at end, {:desc, DateTime})
          |> List.first()

        # Return analytics data point
        %{
          date: date,
          install_size: latest_bundle.install_size,
          bundle_id: latest_bundle.id
        }
      end)
      |> Enum.sort_by(fn %{date: date} -> date end)
      |> Map.new(fn %{date: date, install_size: install_size} -> {date, install_size} end)

    date_period
    |> date_range_for_date_period(start_datetime: start_datetime, end_datetime: end_datetime)
    |> Enum.map(fn date ->
      average = Map.get(bundle_install_sizes, date)

      %{
        date: date,
        bundle_install_size:
          if is_nil(average) do
            find_fallback_size(bundle_install_sizes, date)
          else
            average
          end
      }
    end)
  end

  defp find_fallback_size(bundle_sizes, date) do
    1..7
    |> Enum.map(fn days_back ->
      previous_date = Date.add(date, -days_back)
      Map.get(bundle_sizes, previous_date)
    end)
    |> Enum.find(&(not is_nil(&1))) || 0
  end

  def bundle_download_size_analytics(%Project{} = project, opts \\ []) do
    start_datetime = Keyword.get(opts, :start_datetime, DateTime.add(DateTime.utc_now(), -30, :day))
    end_datetime = Keyword.get(opts, :end_datetime, DateTime.utc_now())
    date_period = date_period(start_datetime: start_datetime, end_datetime: end_datetime)
    # Group bundles by date
    bundle_download_sizes =
      project
      |> project_bundles_by_date(opts)
      |> Enum.map(fn {date, bundles} ->
        # Find the latest bundle for each day
        latest_bundle =
          bundles
          |> Enum.sort_by(fn bundle -> bundle.inserted_at end, {:desc, DateTime})
          |> List.first()

        # Return analytics data point
        %{
          date: date,
          download_size: latest_bundle.download_size,
          bundle_id: latest_bundle.id
        }
      end)
      |> Enum.sort_by(fn %{date: date} -> date end)
      |> Map.new(fn %{date: date, download_size: download_size} -> {date, download_size} end)

    date_period
    |> date_range_for_date_period(start_datetime: start_datetime, end_datetime: end_datetime)
    |> Enum.map(fn date ->
      average = Map.get(bundle_download_sizes, date)

      %{
        date: date,
        bundle_download_size:
          if is_nil(average) do
            find_fallback_size(bundle_download_sizes, date)
          else
            average
          end
      }
    end)
  end

  defp project_bundles_by_date(%Project{} = project, opts) do
    start_datetime = Keyword.get(opts, :start_datetime, DateTime.add(DateTime.utc_now(), -30, :day))
    end_datetime = Keyword.get(opts, :end_datetime, DateTime.utc_now())
    git_branch = Keyword.get(opts, :git_branch)
    type = Keyword.get(opts, :type)
    name = Keyword.get(opts, :name)
    date_period = date_period(start_datetime: start_datetime, end_datetime: end_datetime)

    bucket = date_bucket(date_period)

    query =
      from(b in Bundle)
      |> where([b], b.project_id == ^project.id)
      |> where([b], b.inserted_at >= ^start_datetime and b.inserted_at <= ^end_datetime)
      |> then(&if(is_nil(git_branch), do: &1, else: where(&1, [b], b.git_branch == ^git_branch)))
      |> then(&if(is_nil(type), do: &1, else: where(&1, [b], b.type == ^Atom.to_string(type))))
      |> then(&if(is_nil(name), do: &1, else: where(&1, [b], b.name == ^name)))
      |> group_by(^bucket)
      |> select([b], %{
        id: fragment("argMax(?, ?)", b.id, b.inserted_at),
        inserted_at: max(b.inserted_at),
        install_size: fragment("argMax(?, ?)", b.install_size, b.inserted_at),
        download_size: fragment("tupleElement(argMax(tuple(?), ?), 1)", b.download_size, b.inserted_at)
      })

    query
    |> ClickHouseRepo.all()
    |> Enum.map(fn bundle ->
      inserted_at = from_naive_usec(bundle.inserted_at)
      bundle = %{bundle | inserted_at: inserted_at}

      date =
        case date_period do
          :hour -> bundle.inserted_at |> DateTime.truncate(:second) |> truncate_to_hour()
          :day -> DateTime.to_date(bundle.inserted_at)
          :month -> bundle.inserted_at |> DateTime.to_date() |> Timex.beginning_of_month()
        end

      Map.put(bundle, :date, date)
    end)
    |> Enum.group_by(fn bundle -> bundle.date end)
  end

  defp date_bucket(:hour), do: dynamic([b], fragment("toStartOfHour(?, 'UTC')", b.inserted_at))
  defp date_bucket(:day), do: dynamic([b], fragment("toStartOfDay(?, 'UTC')", b.inserted_at))
  defp date_bucket(:month), do: dynamic([b], fragment("toStartOfMonth(?, 'UTC')", b.inserted_at))

  defp truncate_to_hour(%DateTime{} = dt) do
    %{dt | minute: 0, second: 0, microsecond: {0, 0}}
  end

  defp date_period(opts) do
    start_datetime = Keyword.get(opts, :start_datetime)
    end_datetime = Keyword.get(opts, :end_datetime)
    days_delta = Date.diff(DateTime.to_date(end_datetime), DateTime.to_date(start_datetime))

    cond do
      days_delta <= 1 -> :hour
      days_delta >= 60 -> :month
      true -> :day
    end
  end

  defp date_range_for_date_period(:hour, opts) do
    start_datetime = DateTime.truncate(Keyword.get(opts, :start_datetime), :second)
    end_datetime = DateTime.truncate(Keyword.get(opts, :end_datetime), :second)

    start_datetime
    |> Stream.iterate(&DateTime.add(&1, 1, :hour))
    |> Enum.take_while(&(DateTime.compare(&1, end_datetime) != :gt))
  end

  defp date_range_for_date_period(date_period, opts) do
    start_datetime = Keyword.get(opts, :start_datetime)
    end_datetime = Keyword.get(opts, :end_datetime)
    start_date = DateTime.to_date(start_datetime)
    end_date = DateTime.to_date(end_datetime)

    start_date
    |> Date.range(end_date)
    |> Enum.filter(fn date ->
      case date_period do
        :month ->
          date.day == 1

        :day ->
          true
      end
    end)
  end

  def default_app(%Project{} = project) do
    apps = distinct_project_app_bundles(project)

    if Enum.empty?(apps) do
      nil
    else
      (Enum.find(apps, &Enum.member?(&1.supported_platforms, :ios)) ||
         List.first(apps)).name
    end
  end

  def has_bundles_in_project_default_branch?(%Project{} = project, opts \\ []) do
    name = Keyword.get(opts, :name)

    from(b in Bundle)
    |> where([b], b.project_id == ^project.id)
    |> where([b], b.git_branch == ^project.default_branch)
    |> then(&if(is_nil(name), do: &1, else: where(&1, [b], b.name == ^name)))
    |> limit(1)
    |> ClickHouseRepo.exists?()
  end

  def has_bundles_in_project?(%Project{} = project) do
    from(b in Bundle)
    |> where([b], b.project_id == ^project.id)
    |> limit(1)
    |> ClickHouseRepo.exists?()
  end

  def delete_bundle!(%Bundle{} = bundle) do
    # ClickHouse mutations are async by default; force `mutations_sync = 1`
    # so the row is gone by the time the call returns and follow-up reads
    # (including the dashboard redirect) cannot observe it.
    IngestRepo.query!(
      "ALTER TABLE bundles DELETE WHERE id = {bundle_id:UUID} SETTINGS mutations_sync = 1",
      %{"bundle_id" => bundle.id}
    )

    IngestRepo.query!(
      "ALTER TABLE artifacts DELETE WHERE bundle_id = {bundle_id:UUID} SETTINGS mutations_sync = 1",
      %{"bundle_id" => bundle.id}
    )

    :ok
  end

  def get_project_bundle_thresholds(%Project{} = project) do
    Repo.all(from(bt in BundleThreshold, where: bt.project_id == ^project.id, order_by: [asc: bt.inserted_at]))
  end

  def get_bundle_threshold(id) do
    case Repo.get(BundleThreshold, id) do
      nil -> {:error, :not_found}
      threshold -> {:ok, threshold}
    end
  end

  def create_bundle_threshold(attrs) do
    %BundleThreshold{id: UUIDv7.generate()}
    |> BundleThreshold.changeset(attrs)
    |> Repo.insert()
  end

  def update_bundle_threshold(%BundleThreshold{} = threshold, attrs) do
    threshold
    |> BundleThreshold.changeset(attrs)
    |> Repo.update()
  end

  def delete_bundle_threshold(%BundleThreshold{} = threshold) do
    Repo.delete(threshold)
  end

  def evaluate_project_thresholds(%Project{} = project, %Bundle{} = bundle) do
    thresholds = get_project_bundle_thresholds(project)

    Enum.reduce_while(thresholds, :ok, fn threshold, :ok ->
      case evaluate_single_threshold(project, bundle, threshold) do
        :ok -> {:cont, :ok}
        {:violated, _, _} = violation -> {:halt, violation}
      end
    end)
  end

  defp evaluate_single_threshold(project, bundle, threshold) do
    cond do
      threshold.bundle_name && threshold.bundle_name != bundle.name ->
        :ok

      threshold.tag && threshold.tag not in (bundle.custom_tags || []) ->
        :ok

      true ->
        evaluate_threshold_against_baseline(project, bundle, threshold)
    end
  end

  defp evaluate_threshold_against_baseline(project, bundle, threshold) do
    baseline =
      last_project_bundle(project,
        git_branch: threshold.baseline_branch,
        name: bundle.name,
        tag: threshold.tag,
        type: bundle.type,
        supported_platforms: bundle.supported_platforms,
        fallback: false
      )

    check_threshold_deviation(threshold, bundle, baseline)
  end

  defp check_threshold_deviation(_threshold, _bundle, nil), do: :ok

  defp check_threshold_deviation(threshold, bundle, baseline) do
    {current_size, baseline_size} =
      case threshold.metric do
        :install_size -> {bundle.install_size, baseline.install_size}
        :download_size -> {bundle.download_size, baseline.download_size}
      end

    if is_nil(current_size) || is_nil(baseline_size) do
      :ok
    else
      growth = current_size - baseline_size

      if threshold_exceeded?(threshold, growth, baseline_size) do
        deviation = if baseline_size == 0, do: nil, else: growth / baseline_size * 100
        {:violated, threshold, %{current_size: current_size, baseline_size: baseline_size, deviation: deviation}}
      else
        :ok
      end
    end
  end

  defp threshold_exceeded?(%{deviation_bytes: bytes}, growth, _baseline_size) when is_integer(bytes), do: growth > bytes
  defp threshold_exceeded?(_threshold, _growth, 0), do: false

  defp threshold_exceeded?(%{deviation_percentage: percentage}, growth, baseline_size) do
    growth / baseline_size * 100 > percentage
  end

  def list_bundle_size_approvers(%Project{} = project) do
    Repo.all(from(a in BundleSizeApprover, where: a.project_id == ^project.id, order_by: [asc: a.github_handle]))
  end

  def get_bundle_size_approver(%Project{} = project, id) do
    case Repo.get_by(BundleSizeApprover, id: id, project_id: project.id) do
      nil -> {:error, :not_found}
      approver -> {:ok, approver}
    end
  rescue
    Ecto.Query.CastError -> {:error, :not_found}
  end

  @doc """
  Adds an approver by GitHub username.

  The username is resolved against GitHub so the row can store the account's
  numeric id, which is what authorization compares. A username is not a
  durable identifier: its owner can change it, and the old one becomes
  available for someone else to claim, so an allowlist keyed on it can be
  inherited. Resolving also rejects a username that does not exist, which a
  format check alone cannot do.
  """
  def add_bundle_size_approver(%Project{} = project, handle) do
    handle = normalize_github_handle(handle)

    # Checked before the call rather than only in the changeset, which runs at
    # insert time. Input that cannot be a username has no account to find, so
    # asking GitHub about it is a wasted round-trip.
    if BundleSizeApprover.valid_handle?(handle) do
      resolve_and_insert_approver(project, handle)
    else
      {:error, :invalid_github_handle}
    end
  end

  defp resolve_and_insert_approver(project, handle) do
    case VCS.get_user_by_username(%{username: handle, project: project}) do
      {:ok, %VCS.User{id: github_id, username: username}} when is_binary(github_id) ->
        %BundleSizeApprover{id: UUIDv7.generate()}
        |> BundleSizeApprover.changeset(%{
          project_id: project.id,
          github_handle: username,
          github_id: github_id
        })
        |> Repo.insert()

      {:error, :no_vcs_connection} = error ->
        error

      {:error, :not_found} ->
        {:error, :github_user_not_found}

      # Anything else means GitHub could not be asked, which must not be
      # reported to the caller as the account not existing.
      _ ->
        {:error, :github_unavailable}
    end
  end

  @doc """
  The project a bundle belongs to, without loading the bundle itself.

  `get_bundle/2` builds the artifact tree, which is an unbounded read over
  ClickHouse plus an in-memory recursive build. Callers that only need to know
  which project owns a bundle should not pay for that, especially inside a
  webhook GitHub gives about ten seconds.
  """
  def get_bundle_project_id(bundle_id) do
    case Ecto.UUID.cast(bundle_id) do
      {:ok, uuid} ->
        ClickHouseRepo.one(from(b in Bundle, where: b.id == type(^uuid, Ecto.UUID), select: b.project_id))

      :error ->
        nil
    end
  end

  def delete_bundle_size_approver(%BundleSizeApprover{} = approver) do
    Repo.delete(approver)
  end

  @doc """
  Whether the GitHub user who requested the `accept_bundle_size` check run
  action is allowed to accept a size increase for `project`.

  `:everyone` applies no check of its own. GitHub only offers the button to
  someone with write access to the repository, which is the effective floor
  either way, and this policy leaves it there.

  `:selected` matches the allowlist on GitHub's numeric id for the sender,
  which is recorded when the approver is added. Nothing here resolves the
  sender to a Tuist account, so the policy works the same for members who
  sign in through SSO and have never linked GitHub.
  """
  def authorize_bundle_size_approval(project, sender)

  def authorize_bundle_size_approval(%Project{bundle_size_approval_policy: :everyone}, _sender), do: :ok

  def authorize_bundle_size_approval(%Project{bundle_size_approval_policy: :selected} = project, %{id: github_id})
      when is_binary(github_id) and github_id != "" do
    if Repo.exists?(from(a in BundleSizeApprover, where: a.project_id == ^project.id and a.github_id == ^github_id)) do
      :ok
    else
      {:error, :not_an_approver}
    end
  end

  def authorize_bundle_size_approval(%Project{bundle_size_approval_policy: :selected}, _sender),
    do: {:error, :not_an_approver}

  @doc """
  Records who accepted a bundle size increase.

  Lives in Postgres rather than on the bundle row because `bundles` is a
  ClickHouse MergeTree, where updating a single row is an asynchronous
  mutation.

  The GitHub handle is always stored; the Tuist user is resolved on a
  best-effort basis and stays `nil` for a sender who never linked GitHub.
  Resolution here never gates the acceptance, so it runs under every policy.
  It looks the sender's id up as a github.com sign-in, so callers pass a nil
  id for a sender from another GitHub host (GitHub Enterprise Server).
  """
  def record_bundle_size_approval(%{bundle_id: bundle_id, project_id: project_id, sender: sender}) do
    attrs = %{
      bundle_id: bundle_id,
      project_id: project_id,
      approved_by_handle: normalize_github_handle(sender.handle),
      approved_by_user_id: sender |> user_for_github_sender() |> then(&(&1 && &1.id))
    }

    %BundleSizeApproval{id: UUIDv7.generate()}
    |> BundleSizeApproval.changeset(attrs)
    |> Repo.insert(on_conflict: :nothing, conflict_target: :bundle_id)
  end

  def get_bundle_size_approval(bundle_id) do
    BundleSizeApproval
    |> Repo.get_by(bundle_id: bundle_id)
    |> Repo.preload(:approved_by_user)
  end

  defp user_for_github_sender(%{id: nil}), do: nil

  defp user_for_github_sender(%{id: id}) do
    case Accounts.get_oauth2_identity_by_provider_and_id(:github, id) do
      nil -> nil
      identity -> Accounts.get_user_by_id(identity.user_id)
    end
  end

  defp user_for_github_sender(_sender), do: nil

  defp normalize_github_handle(nil), do: ""

  defp normalize_github_handle(handle) do
    handle |> String.trim() |> String.trim_leading("@") |> String.downcase()
  end

  defp flatten_artifacts(artifacts, bundle_id, parent_id, current_timestamp) do
    valid_artifact_types = Enum.map(Artifact.artifact_types(), &Atom.to_string/1)

    Enum.flat_map(artifacts, fn artifact ->
      artifact_id = UUIDv7.generate()
      artifact_type = Atom.to_string(Map.fetch!(artifact, :artifact_type))

      if !Enum.member?(valid_artifact_types, artifact_type) do
        raise "Invalid artifact type: #{artifact_type}. Must be one of #{inspect(valid_artifact_types)}."
      end

      current_artifact = %{
        id: artifact_id,
        artifact_type: artifact_type,
        path: Map.get(artifact, :path),
        size: Map.get(artifact, :size),
        shasum: Map.get(artifact, :shasum),
        bundle_id: bundle_id,
        artifact_id: parent_id,
        inserted_at: current_timestamp,
        updated_at: current_timestamp
      }

      children = Map.get(artifact, :children) || []
      child_artifacts = flatten_artifacts(children, bundle_id, artifact_id, current_timestamp)

      [current_artifact | child_artifacts]
    end)
  end
end
