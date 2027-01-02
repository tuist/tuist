defmodule Tuist.AppBuilds do
  @moduledoc """
  A module to deal with Tuist app builds and associated previews.
  """
  import Ecto.Query

  alias Tuist.AppBuilds.AppBuild
  alias Tuist.AppBuilds.Preview
  alias Tuist.Authorization
  alias Tuist.Projects.Project
  alias Tuist.Repo
  alias Tuist.Runners.RemoteBuilds.RemoteBuild

  # Longer than a `tuist share` upload of the largest preview takes.
  @abandoned_upload_seconds 3600

  @preview_install_salt "preview_install"
  @preview_install_token_ttl_seconds 24 * 60 * 60
  @preview_icon_salt "preview_icon"
  @preview_icon_token_period_seconds 24 * 60 * 60
  @latest_preview_dimensions [:bundle_identifier, :platform, :artifact_type]

  def create_preview(attrs) do
    %Preview{}
    |> Preview.create_changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Finds an existing preview with matching identifying metadata or creates
  a new one. Returns `{:ok, preview, :created}` when a new row was
  inserted and `{:ok, preview, :reused}` when an existing one was
  returned, so callers (e.g. webhook dispatch) can differentiate the two
  cases. A remote build's preview never matches: a shared build that joined it
  would be hidden with it.
  """
  def find_or_create_preview(%{project_id: project_id} = attrs) do
    track = Map.get(attrs, :track) || ""
    release_notes = normalize_release_notes(Map.get(attrs, :release_notes))

    identity =
      attrs
      |> Map.take([:display_name, :bundle_identifier, :created_by_account_id, :git_commit_sha, :version])
      |> Enum.reject(fn {_, value} -> is_nil(value) end)

    preview =
      from(p in Preview, as: :preview)
      |> where([p], p.project_id == ^project_id and p.track == ^track)
      |> where(^identity)
      |> match_uploader(attrs)
      |> query_hiding_remote_builds([])
      |> limit(1)
      |> Repo.one()

    if is_nil(preview) do
      with {:ok, created} <- create_preview(Map.merge(attrs, %{track: track, release_notes: release_notes})) do
        {:ok, created, :created}
      end
    else
      reuse_preview_with_release_notes(preview, release_notes)
    end
  end

  # During rolling upgrades an older writer only knows the linked account.
  # A missing account must never turn the uploader into a wildcard.
  defp match_uploader(query, %{created_by_user_id: nil, created_from_ci: true}) do
    where(query, [p], is_nil(p.created_by_user_id) and (p.created_from_ci or is_nil(p.created_from_ci)))
  end

  defp match_uploader(query, %{created_by_user_id: id, created_by_account_id: account_id}) when is_integer(id) do
    if is_nil(account_id) do
      where(query, [p], p.created_by_user_id == ^id)
    else
      where(query, [p], p.created_by_user_id == ^id or is_nil(p.created_from_ci))
    end
  end

  defp match_uploader(query, _attrs), do: query

  def app_build_by_id(id, opts \\ []) do
    if Tuist.UUIDv7.valid?(id) do
      preload = Keyword.get(opts, :preload, [])
      project_id = Keyword.get(opts, :project_id)

      query = from(a in AppBuild, where: a.id == ^id)

      query =
        if is_nil(project_id),
          do: query,
          else: from(a in query, join: p in assoc(a, :preview), where: p.project_id == ^project_id)

      case Repo.one(query) do
        nil -> {:error, :not_found}
        %AppBuild{} = app_build -> {:ok, Repo.preload(app_build, preload)}
      end
    else
      {:error, "The provided app build identifier #{id} doesn't have a valid format."}
    end
  end

  @doc """
  Finds the latest preview on the same track (bundle identifier, git branch, and track) as the app build
  identified by the given binary ID and build version.

  Only previews that have at least one app build with a matching supported platform are considered.

  Returns `{:ok, preview}` if found, `{:error, :not_found}` otherwise. Remote
  builds' previews count only with `remote_builds: true`, as in `list_previews/2`.
  """
  def latest_preview_for_binary_id_and_build_version(binary_id, build_version, %Project{} = project, opts \\ []) do
    preload = Keyword.get(opts, :preload, [])
    supported_types = Keyword.get(opts, :supported_types, Ecto.Enum.values(AppBuild, :type))

    with {:ok, app_build} <-
           app_build_by_binary_id_and_build_version(binary_id, build_version, preload: [:preview]),
         %Preview{bundle_identifier: bundle_identifier, git_branch: git_branch, track: track}
         when not is_nil(bundle_identifier) <- app_build.preview do
      normalized_track = track || ""

      supported_platforms_as_integers =
        app_build.supported_platforms
        |> Enum.filter(&(&1 in Keyword.get(opts, :supported_platforms, app_build.supported_platforms)))
        |> Enum.map(&Ecto.Enum.mappings(AppBuild, :supported_platforms)[&1])

      git_branch_filter =
        if is_nil(git_branch),
          do: dynamic([p], is_nil(p.git_branch)),
          else: dynamic([p], p.git_branch == ^git_branch)

      preview =
        from(p in Preview,
          as: :preview,
          join: ab in AppBuild,
          on: ab.preview_id == p.id,
          where: p.project_id == ^project.id,
          where: p.bundle_identifier == ^bundle_identifier,
          where: ^git_branch_filter,
          where: p.track == ^normalized_track,
          where: ab.type in ^supported_types and ab.upload_completed,
          where: fragment("? && ?", ab.supported_platforms, ^supported_platforms_as_integers),
          order_by: [desc: p.inserted_at],
          limit: 1,
          preload: ^preload
        )
        |> query_hiding_remote_builds(opts)
        |> Repo.one()

      case preview do
        nil -> {:error, :not_found}
        %Preview{} -> {:ok, preview}
      end
    else
      _ -> {:error, :not_found}
    end
  end

  defp app_build_by_binary_id_and_build_version(binary_id, build_version, _opts)
       when is_nil(binary_id) or is_nil(build_version) do
    {:error, :not_found}
  end

  defp app_build_by_binary_id_and_build_version(binary_id, build_version, opts) do
    preload = Keyword.get(opts, :preload, [])

    case Repo.get_by(AppBuild, binary_id: binary_id, build_version: build_version) do
      nil -> {:error, :not_found}
      %AppBuild{} = app_build -> {:ok, Repo.preload(app_build, preload)}
    end
  end

  def create_app_build(attrs) do
    %AppBuild{}
    |> AppBuild.create_changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Inserts the app build a `tuist share` upload starts, not completed until
  `mark_upload_completed/1`. When an earlier upload of the same binary
  (`binary_id` and `build_version`) in the same project never completed, the
  upload takes over that build instead of conflicting with it, so a share that
  failed or was cancelled midway can be retried: at once when it is the same
  share again (same preview and type, so the same artifact under the same
  key), otherwise once nothing has started it for
  `#{div(@abandoned_upload_seconds, 60)}` minutes. An upload that may still be
  running for another preview keeps its build, and the start conflicts.
  """
  def start_app_build(attrs) do
    attrs = Map.put(attrs, :upload_completed, false)

    case create_app_build(attrs) do
      {:error, %Ecto.Changeset{errors: errors}} = error ->
        if Keyword.has_key?(errors, :binary_id), do: take_over_unfinished_app_build(attrs, error), else: error

      result ->
        result
    end
  end

  # The row is locked, so a complete or another takeover that commits first
  # is seen: PostgreSQL rechecks the conditions on the locked row.
  defp take_over_unfinished_app_build(attrs, conflict) do
    now = DateTime.utc_now(:second)
    abandoned_before = DateTime.add(now, -@abandoned_upload_seconds, :second)
    project_previews = from(p in Preview, where: p.project_id == ^attrs.project_id, select: p.id)

    Repo.transaction(fn ->
      unfinished =
        Repo.one(
          from(ab in AppBuild,
            where: ab.binary_id == ^attrs.binary_id and ab.build_version == ^attrs.build_version,
            where: ab.type != :apk and not ab.upload_completed and ab.preview_id in subquery(project_previews),
            where: (ab.preview_id == ^attrs.preview_id and ab.type == ^attrs.type) or ab.updated_at < ^abandoned_before,
            lock: "FOR UPDATE"
          )
        )

      with %AppBuild{} = app_build <- unfinished,
           # A new upload starts its own retention window, which retention
           # reads from `inserted_at`.
           {:ok, app_build} <-
             app_build
             |> AppBuild.create_changeset(
               attrs
               |> Map.take([:preview_id, :type, :supported_platforms, :supported_architectures])
               |> Map.put(:inserted_at, now)
             )
             |> Repo.update(force: true) do
        app_build
      else
        nil -> conflict |> elem(1) |> Repo.rollback()
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end)
  end

  # Storage completes outside the transaction. Only the current upload can
  # publish, and the build and its preview's platforms become visible together.
  def mark_upload_completed(%AppBuild{} = upload) do
    Repo.transaction(fn ->
      current =
        from(b in AppBuild,
          where: b.id == ^upload.id and b.preview_id == ^upload.preview_id and b.type == ^upload.type,
          where: b.inserted_at == ^upload.inserted_at and is_nil(b.artifact_storage_key),
          lock: "FOR UPDATE"
        )

      case Repo.one(current) do
        nil ->
          Repo.rollback(:stale_upload)

        %{upload_completed: true} ->
          :already_completed

        build ->
          completed = build |> Ecto.Changeset.change(upload_completed: true) |> Repo.update!()
          preview = update_preview_with_app_build(build.preview_id, completed)
          {:published, %{completed | preview: preview}}
      end
    end)
  end

  def update_preview_with_app_build(preview_id, app_build) do
    {:ok, preview} =
      Repo.transaction(fn ->
        preview = Repo.one!(from(p in Preview, where: p.id == ^preview_id, lock: "FOR UPDATE"))

        preview
        |> Preview.create_changeset(%{
          supported_platforms: Enum.uniq(preview.supported_platforms ++ app_build.supported_platforms)
        })
        |> Repo.update!()
      end)

    preview
  end

  def has_previews?(%Project{id: project_id}) do
    Repo.exists?(from(p in Preview, where: p.project_id == ^project_id))
  end

  def project_ids_with_previews(projects) do
    ids = Enum.map(projects, & &1.id)
    Repo.all(from(p in Preview, where: p.project_id in ^ids, select: p.project_id, distinct: true))
  end

  def list_preview_tracks(%Project{id: project_id}, opts \\ []) do
    tracks =
      from(p in Preview,
        as: :preview,
        where: p.project_id == ^project_id and not is_nil(p.bundle_identifier) and p.bundle_identifier != "",
        group_by: p.track,
        order_by: p.track,
        select: %{name: min(fragment("?::text", p.track)), count: count(p.id)}
      )
      # Counts only previews `list_previews/2` lists.
      |> query_hiding_previews_without_uploaded_builds()
      |> query_hiding_remote_builds(opts)
      |> Repo.all()

    %{
      total_count: Enum.sum(Enum.map(tracks, & &1.count)),
      tracks: Enum.reject(tracks, &(&1.name in [nil, ""]))
    }
  end

  @doc """
  Lists previews. Those of remote builds are left out unless `remote_builds: true`,
  which only readers `:remote_build_preview_read` authorizes may get.
  """
  def list_previews(attrs, opts \\ []) do
    preload = Keyword.get(opts, :preload, [])

    from(p in Preview, as: :preview)
    |> preload(^preload)
    |> query_with_search_when_needed(opts)
    |> query_with_supported_platforms_when_needed(opts)
    |> query_hiding_previews_without_uploaded_builds()
    |> query_hiding_remote_builds(opts)
    |> query_with_distinct_when_needed(attrs, opts)
    |> query_hiding_unfinished_uploads_when_needed(opts)
    |> Flop.validate_and_run!(attrs, for: Preview)
  end

  @doc """
  Gets the latest preview of each app variant for a given project.

  A variant is a bundle identifier, one platform, and the artifact type of the
  finished build for that platform. A preview covering several platforms
  belongs to several variants, so a newer preview that adds a platform replaces
  the older ones, and Once's one-preview-per-platform publications each keep
  their own card. Only platforms recorded on the preview count, and the server
  records them when an upload completes, so a build whose upload is still
  running or was abandoned does not create a variant.

  A preview without platforms is either an upload that never finished or a
  preview created before platforms were recorded. It is left out only when the
  same app has a preview with platforms on the same branch, so apps that only
  have older previews keep their card. Variants come from columns every client
  and server version writes, so they need no migration.

  Remote builds' previews count only with `remote_builds: true`, as in
  `list_previews/2`.
  """
  def latest_previews_with_distinct_bundle_ids(%Project{} = project, opts \\ []) do
    remote_builds = Keyword.get(opts, :remote_builds, false)

    filters = [
      %{field: :project_id, op: :==, value: project.id}
    ]

    filters =
      if is_nil(latest_preview(project, git_branch: project.default_branch, remote_builds: remote_builds)) do
        filters
      else
        filters ++ [%{field: :git_branch, op: :==, value: project.default_branch}]
      end

    {previews, _meta} =
      list_previews(
        %{
          first: 20,
          filters: filters,
          order_by: [:inserted_at],
          order_directions: [:desc]
        },
        distinct: @latest_preview_dimensions,
        hide_unfinished_uploads: true,
        remote_builds: remote_builds,
        preload: [:app_builds, project: :account]
      )

    previews
  end

  defp query_with_search_when_needed(query, opts) do
    opts
    |> Keyword.get(:search)
    |> List.wrap()
    |> Enum.reject(&(&1 == ""))
    |> Enum.reduce(query, fn search, query ->
      where(
        query,
        [p],
        fragment("strpos(lower(?), lower(?)) > 0", p.display_name, ^search) or
          fragment("strpos(lower(?), lower(?)) > 0", p.release_notes, ^search)
      )
    end)
  end

  defp query_with_distinct_when_needed(query, attrs, opts) do
    case Keyword.get(opts, :distinct, []) do
      [] ->
        query

      distinct_fields ->
        order_by = attrs |> Map.get(:order_by, [:inserted_at]) |> hd()
        order_direction = attrs |> Map.get(:order_directions, [:desc]) |> hd()

        filters =
          attrs
          |> Map.get(:filters, [])
          |> Enum.map(&%Flop.Filter{field: &1.field, op: &1.op, value: &1.value})

        preview_ids =
          query
          |> exclude(:preload)
          |> Flop.query(%Flop{filters: filters}, for: Preview)
          |> join_variants_when_needed(distinct_fields)
          |> order_by([p], {^order_direction, field(p, ^order_by)})
          |> distinct(^Enum.map(distinct_fields, &distinct_expression/1))
          |> select([p], p.id)

        where(query, [p], p.id in subquery(preview_ids))
    end
  end

  # One row per platform recorded on the preview (a single NULL row when it has
  # none), paired with the type of each build covering that platform. The
  # server records a build's platforms on the preview only when its upload
  # completes, so unfinished builds cannot add a variant.
  defp join_variants_when_needed(query, distinct_fields) do
    if Enum.any?(distinct_fields, &(&1 in [:platform, :artifact_type])) do
      join(
        query,
        :inner_lateral,
        [p],
        v in fragment(
          """
          SELECT platform.value AS platform, build.type AS artifact_type
          FROM unnest(CASE WHEN cardinality(?) > 0 THEN ? ELSE ARRAY[NULL::integer] END) AS platform(value)
          LEFT JOIN (
            SELECT app_build.type, app_build.supported_platforms
            FROM app_builds AS app_build
            WHERE app_build.preview_id = ?
          ) AS build ON platform.value = ANY(build.supported_platforms)
          """,
          p.supported_platforms,
          p.supported_platforms,
          p.id
        ),
        on: true,
        as: :variant
      )
    else
      query
    end
  end

  # A preview whose builds all belong to uploads that never completed has
  # nothing to show or download. It goes before the distinct step, so the
  # previous preview of the same app stands in for it, and before pagination.
  # Previews without any build keep their listing.
  defp query_hiding_previews_without_uploaded_builds(query) do
    where(
      query,
      [p],
      exists(from(ab in AppBuild, where: ab.preview_id == parent_as(:preview).id and ab.upload_completed)) or
        not exists(from(ab in AppBuild, where: ab.preview_id == parent_as(:preview).id))
    )
  end

  # The condition `remote_build_preview?/1` checks, for a query.
  defp query_hiding_remote_builds(query, opts) do
    if Keyword.get(opts, :remote_builds, false) do
      query
    else
      where(
        query,
        [p],
        is_nil(p.visibility) or p.visibility != :private or
          not exists(
            from(r in RemoteBuild,
              where: r.project_id == parent_as(:preview).project_id and r.preview_id == parent_as(:preview).id,
              where: r.inserted_at <= parent_as(:preview).inserted_at
            )
          )
      )
    end
  end

  defp distinct_expression(:platform), do: dynamic([variant: v], v.platform)
  defp distinct_expression(:artifact_type), do: dynamic([variant: v], v.artifact_type)
  defp distinct_expression(field), do: dynamic([p], field(p, ^field))

  # Runs after the distinct step so the check only applies to the latest
  # preview of each variant instead of every preview in the project.
  defp query_hiding_unfinished_uploads_when_needed(query, opts) do
    if Keyword.get(opts, :hide_unfinished_uploads, false) do
      where(
        query,
        [p],
        fragment(
          """
          cardinality(?) > 0 OR NOT EXISTS (
            SELECT 1 FROM previews AS other
            WHERE other.project_id = ?
              AND other.bundle_identifier IS NOT DISTINCT FROM ?
              AND other.git_branch IS NOT DISTINCT FROM ?
              AND cardinality(other.supported_platforms) > 0
          )
          """,
          p.supported_platforms,
          p.project_id,
          p.bundle_identifier,
          p.git_branch
        )
      )
    else
      query
    end
  end

  defp query_with_supported_platforms_when_needed(query, opts) do
    supported_platforms = Keyword.get(opts, :supported_platforms, nil)

    if is_nil(supported_platforms) do
      query
    else
      where(
        query,
        [p],
        fragment(
          "? && ?",
          p.supported_platforms,
          ^Enum.map(supported_platforms, &Ecto.Enum.mappings(Preview, :supported_platforms)[&1])
        )
      )

      # We're using a fragment here as Ecto doesn't have first-party support for the && operator.
      # && operator finds rows where arrays have any elements in common.
      # You can find the docs for the && operator here: https://www.postgresql.org/docs/current/functions-array.html
      # Because the arrays are enums and we're using a fragment, we also need to map the preview_supported_platforms to raw integer values.
    end
  end

  def latest_preview(%Project{} = project, opts \\ []) do
    git_branch = Keyword.get(opts, :git_branch, project.default_branch)

    from(p in Preview, as: :preview)
    |> where([p], p.project_id == ^project.id)
    |> then(&if(is_nil(git_branch), do: &1, else: where(&1, [p], p.git_branch == ^git_branch)))
    |> query_hiding_remote_builds(opts)
    |> order_by(desc: :inserted_at)
    |> limit(1)
    |> Repo.one()
  end

  def preview_by_id(id, opts \\ []) do
    if Tuist.UUIDv7.valid?(id) do
      preload = Keyword.get(opts, :preload, [])
      project_id = Keyword.get(opts, :project_id)

      query = from(p in Preview, where: p.id == ^id)

      query =
        if is_nil(project_id),
          do: query,
          else: where(query, [p], p.project_id == ^project_id)

      case Repo.one(query) do
        nil -> {:error, :not_found}
        %Preview{} = preview -> {:ok, Repo.preload(preview, preload)}
      end
    else
      {:error, "The provided preview ID #{id} doesn't have a valid format."}
    end
  end

  def storage_key(%{app_build: %{artifact_storage_key: key}}) when is_binary(key), do: key

  def storage_key(%{account_handle: account_handle, project_handle: project_handle, app_build: app_build}) do
    extension = if app_build.type == :apk, do: "apk", else: "zip"
    "#{String.downcase(account_handle)}/#{String.downcase(project_handle)}/previews/#{app_build.id}.#{extension}"
  end

  def icon_storage_key(%{account_handle: account_handle, project_handle: project_handle, preview_id: preview_id}) do
    "#{String.downcase(account_handle)}/#{String.downcase(project_handle)}/previews/#{preview_id}/icon.png"
  end

  def public_preview?(%Preview{
        visibility: visibility,
        project: %Project{default_previews_visibility: default_visibility}
      }) do
    (visibility || default_visibility) == :public
  end

  @doc """
  Whether a remote build (`tuist xcodebuild --remote`) made the preview: it is
  private and recorded on a build queued before it. Being private is not
  enough, since published packages and older uploads can be too, nor is being
  recorded, since a remote build of unchanged source records the shared
  preview that already holds its app.
  """
  def remote_build_preview?(%Preview{visibility: :private} = preview) do
    Repo.exists?(
      from(r in RemoteBuild,
        where: r.project_id == ^preview.project_id and r.preview_id == ^preview.id,
        where: r.inserted_at <= ^preview.inserted_at
      )
    )
  end

  def remote_build_preview?(%Preview{}), do: false

  @doc """
  Authorizes `subject` to read a preview of `project`: a public project's
  previews are everyone's, except those of remote builds, which hold
  uncommitted work.
  """
  def authorize_preview_read(subject, %Preview{} = preview, %Project{} = project) do
    if remote_build_preview?(preview),
      do: Authorization.authorize(:remote_build_preview_read, subject, project),
      else: Authorization.authorize(:preview_read, subject, project)
  end

  @doc """
  Signs a token that grants access to a preview's install endpoints for 24 hours.
  """
  def preview_install_token(%Preview{id: preview_id}) do
    Phoenix.Token.sign(Tuist.Web.endpoint(), @preview_install_salt, preview_id)
  end

  def verify_preview_install_token(%Preview{id: preview_id}, token) when is_binary(token) do
    case Phoenix.Token.verify(Tuist.Web.endpoint(), @preview_install_salt, token,
           max_age: @preview_install_token_ttl_seconds
         ) do
      {:ok, ^preview_id} -> :ok
      _ -> {:error, :invalid_preview_install_token}
    end
  end

  def verify_preview_install_token(_preview, _token), do: {:error, :invalid_preview_install_token}

  @doc """
  Signs a token that grants access to a preview's icon, and nothing else.

  Native clients cache icons by URL, so the token is signed at the start of the
  current UTC day and stays the same for the whole day. It is accepted for two
  days from then, so a token is valid for at least one day after it is handed out.
  """
  def preview_icon_token(%Preview{id: preview_id}, now \\ System.system_time(:second)) do
    signed_at = now - rem(now, @preview_icon_token_period_seconds)

    Phoenix.Token.sign(Tuist.Web.endpoint(), @preview_icon_salt, preview_id, signed_at: signed_at)
  end

  def verify_preview_icon_token(%Preview{id: preview_id}, token) when is_binary(token) do
    case Phoenix.Token.verify(Tuist.Web.endpoint(), @preview_icon_salt, token,
           max_age: 2 * @preview_icon_token_period_seconds
         ) do
      {:ok, ^preview_id} -> :ok
      _ -> {:error, :invalid_preview_icon_token}
    end
  end

  def verify_preview_icon_token(_preview, _token), do: {:error, :invalid_preview_icon_token}

  def desktop_preview?(%Preview{supported_platforms: [_ | _] = platforms}) do
    Enum.all?(platforms, &(&1 in [:macos, :linux]))
  end

  def desktop_preview?(_preview), do: false

  def supported_platforms_case_values(%Preview{supported_platforms: supported_platforms}) do
    if is_nil(supported_platforms) do
      []
    else
      Enum.map(supported_platforms, &platform_string/1)
    end
  end

  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  def platform_string(supported_platform) do
    case supported_platform do
      :ios -> "iOS"
      :ios_simulator -> "iOS Simulator"
      :tvos -> "tvOS"
      :tvos_simulator -> "tvOS Simulator"
      :watchos -> "watchOS"
      :watchos_simulator -> "watchOS Simulator"
      :visionos -> "visionOS"
      :visionos_simulator -> "visionOS Simulator"
      :macos -> "macOS"
      :android -> "Android"
      :linux -> "Linux"
    end
  end

  def latest_apk_app_build_for_preview(%Preview{} = preview) do
    preview.app_builds
    |> Enum.sort_by(& &1.inserted_at, {:desc, DateTime})
    |> Enum.find(&(&1.type == :apk))
  end

  def latest_ipa_app_build_for_preview(%Preview{} = preview) do
    preview.app_builds
    |> Enum.sort_by(& &1.inserted_at, {:desc, DateTime})
    |> Enum.find(&(&1.type == :ipa))
  end

  def latest_app_build(git_ref, %Project{} = project, opts \\ []) do
    supported_platform = Keyword.get(opts, :supported_platform)

    {:array, enum_el_type} = AppBuild.__schema__(:type, :supported_platforms)

    latest_preview =
      from p in Preview,
        where: p.project_id == ^project.id and p.git_ref == ^git_ref,
        distinct: p.display_name,
        order_by: [asc: p.display_name, desc: p.inserted_at]

    app_build_query =
      from ab in AppBuild,
        where:
          ab.preview_id == parent_as(:p).id and ab.upload_completed and
            (is_nil(type(^supported_platform, ^enum_el_type)) or
               fragment(
                 "? = ANY(?)",
                 type(^supported_platform, ^enum_el_type),
                 ab.supported_platforms
               )),
        order_by: [desc: ab.inserted_at],
        limit: 1

    query =
      from p in subquery(latest_preview),
        as: :p,
        inner_lateral_join: ab in subquery(app_build_query),
        on: true,
        order_by: [desc: p.inserted_at],
        limit: 1,
        select: ab

    Repo.one(query)
  end

  def delete_preview!(%Preview{} = preview) do
    deleted = Repo.delete!(preview)
    # `preview` retains its in-memory fields and project_id post-delete, so the
    # dispatcher can resolve the owning account before the row is gone for good.
    Tuist.Webhooks.Dispatcher.dispatch_preview_deleted(preview)
    deleted
  end

  defp normalize_release_notes(notes) when is_binary(notes) do
    if String.trim(notes) == "", do: nil, else: notes
  end

  defp normalize_release_notes(notes), do: notes

  defp reuse_preview_with_release_notes(preview, nil), do: {:ok, preview, :reused}

  defp reuse_preview_with_release_notes(preview, notes) do
    changeset = Preview.create_changeset(preview, %{release_notes: notes})

    if changeset.valid? do
      query =
        from(p in Preview,
          where: p.id == ^preview.id and is_nil(p.release_notes),
          select: p
        )

      case Repo.update_all(query, set: [release_notes: notes, updated_at: DateTime.utc_now(:second)]) do
        {1, [updated]} -> {:ok, updated, :reused}
        {0, []} -> {:ok, Repo.reload!(preview), :reused}
      end
    else
      {:error, changeset}
    end
  end
end
