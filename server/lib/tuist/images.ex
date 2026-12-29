defmodule Tuist.Images do
  @moduledoc """
  Account image source registrations shared by runners and sandboxes.

  Sources are immutable and digest-pinned. A tag is resolved to the digest its
  registry serves when the image is registered or updated (`Reference.pin/1`)
  and kept as `source_ref`, so an update without a source resolves it again.
  Registration does not check architecture or the guest contract.
  Nothing fetches or executes an image here. A converted image can be selected
  as a Linux sandbox's template (`sandbox_template/1`), and a Linux runner
  profile can run one that converted (`runner_image/2`).
  Callers authorize the account before entering this context; every lookup and deletion also scopes by that account.
  """

  import Ecto.Query

  alias Ecto.Changeset
  alias Tuist.Accounts.Account
  alias Tuist.Accounts.Audit
  alias Tuist.Images.Builds
  alias Tuist.Images.Image
  alias Tuist.Images.Reference
  alias Tuist.Images.Registry
  alias Tuist.Images.RegistryCleanupWorker
  alias Tuist.Images.Version
  alias Tuist.Repo
  alias Tuist.Runners.Profile
  alias Tuist.Runners.WorkflowJob
  alias Tuist.Sandboxes.AgentEnvironment
  alias Tuist.Sandboxes.Sandbox

  require Logger

  @max_per_account 20

  # A converted image runs as sandbox template `img-<artifact sha256>`, which
  # sandboxd installs under no other name, so a template holds the same bytes
  # on every node whichever account installed it first.
  @sandbox_template_prefix "img-"
  # Grown sparse on the node, like the `ci` template's rootfs. The builder
  # caps an image's content at 8 GiB.
  @sandbox_rootfs_bytes 16 * 1024 * 1024 * 1024

  def max_per_account, do: @max_per_account

  def sandbox_rootfs_bytes, do: @sandbox_rootfs_bytes

  @doc "Whether `template` names a converted account image."
  def sandbox_template?(template) when is_binary(template), do: String.starts_with?(template, @sandbox_template_prefix)
  def sandbox_template?(_template), do: false

  @doc "The sandbox template a converted image runs as; `nil` before it converted or once it expired."
  def sandbox_template(%Image{state: "converted", artifact: %{"sha256" => sha256}}) when is_binary(sha256),
    do: @sandbox_template_prefix <> sha256

  def sandbox_template(%Image{}), do: nil

  @doc """
  A message naming every invalid field of a failed registration.
  """
  def registration_error_message(%Changeset{} = changeset) do
    details =
      changeset
      |> Tuist.Ecto.Utils.errors_on()
      |> Enum.map_join("; ", fn {field, messages} -> "#{field} #{Enum.join(messages, ", ")}" end)

    "The image registration is invalid: #{details}"
  end

  @doc """
  An image as the REST API and the MCP tools return it, with its pending
  update (`update_source/3`). Pass the update when it is already loaded, as
  `pending_updates/1` returns them for a list.
  """
  def serialize(%Image{} = image, pending \\ :fetch, references \\ :fetch) do
    pending = if pending == :fetch, do: pending_update(image), else: pending
    references = if references == :fetch, do: references_of(image), else: references

    image
    |> Map.take([
      :id,
      :name,
      :source,
      :source_ref,
      :dockerfile,
      :target_platform,
      :state,
      :build_id,
      :build_error,
      :build_message
    ])
    |> Map.merge(%{
      sandbox_template: sandbox_template(image),
      build_phase: Builds.phase(image),
      pending_update:
        pending &&
          pending
          |> Map.take([:source, :source_ref, :dockerfile, :state, :build_id, :build_error, :build_message])
          |> Map.put(:build_phase, Builds.phase(pending)),
      used_by: Enum.map(references, &Map.update!(&1, :kind, fn kind -> Atom.to_string(kind) end)),
      inserted_at: DateTime.to_iso8601(image.inserted_at),
      updated_at: DateTime.to_iso8601(image.updated_at)
    })
  end

  @doc "The account's images as `serialize/2` returns them."
  def serialize_all(%Account{} = account) do
    pending = pending_updates(account)
    references = references(account)
    Enum.map(list(account), &serialize(&1, Map.get(pending, &1.id), Map.get(references, &1.id, [])))
  end

  @doc """
  The account's converted image whose artifact `template` names. Other
  accounts' images never match, though a node may hold the same template.
  """
  def runnable(%Account{id: account_id}, @sandbox_template_prefix <> sha256) do
    if Regex.match?(~r/\A[0-9a-f]{64}\z/, sha256) do
      query =
        from i in Image,
          where:
            i.account_id == ^account_id and i.state == "converted" and
              fragment("?->>'sha256'", i.artifact) == ^sha256,
          limit: 1

      case Repo.one(query) do
        %Image{} = image -> {:ok, image}
        nil -> {:error, :not_found}
      end
    else
      {:error, :not_found}
    end
  end

  def runnable(_account, _template), do: {:error, :not_found}

  @doc """
  The sandbox template of the account's converted image `id`, for an agent
  environment to select. Call it inside the transaction that writes the
  selection: it holds the image row until that commits, so
  `expire_unless_selected/2` cannot expire it in between.
  """
  def lock_sandbox_template(%Account{id: account_id}, id) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %Image{} = image <-
           Repo.one(
             from i in Image,
               where: i.id == ^id and i.account_id == ^account_id and i.state == "converted" and is_nil(i.replaces_id),
               lock: "FOR SHARE"
           ),
         template when is_binary(template) <- sandbox_template(image) do
      {:ok, template}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc """
  Expires the converted image `id` of build `build_id` once its artifact is
  due, unless an agent environment selects it: its sessions boot the
  artifact's template, so it is kept for as long as one does. Answers
  `:selected` for a kept image, else `:expired`, also when there was nothing
  to expire.
  """
  def expire_unless_selected(_id, build_id) do
    Repo.transaction(fn ->
      # By build alone: an update's build ran as a candidate row and now
      # belongs to the image it replaced (`promote!/1`).
      image =
        Repo.one(from i in Image, where: i.build_id == ^build_id and i.state == "converted", lock: "FOR UPDATE")

      cond do
        is_nil(image) ->
          :expired

        Repo.exists?(from e in AgentEnvironment, where: e.account_image_id == ^image.id) ->
          :selected

        true ->
          image
          |> Changeset.change(state: "expired", artifact: nil, updated_at: DateTime.utc_now(:second))
          |> Repo.update!()

          :expired
      end
    end)
  end

  # A converted image passed the guest contract; an expired one did too and
  # only lost its sandbox artifact. Runners pull the OCI source itself, so
  # both can run CI.
  @runner_states ~w(converted expired)

  @doc """
  The account's image a runner profile may run: one that passed the guest
  contract. Runners pull its OCI source, not the converted artifact.
  """
  def runner_image(%{id: account_id}, id) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %Image{} = image <-
           Repo.one(
             from i in Image,
               where:
                 i.id == ^id and i.account_id == ^account_id and i.state in @runner_states and
                   is_nil(i.replaces_id)
           ) do
      {:ok, image}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc "The largest Dockerfile an image accepts, in bytes."
  defdelegate dockerfile_max_bytes, to: Image

  @doc "Whether a runner can run `image` (`runner_image/2`)."
  def runner_image?(%Image{state: state}), do: state in @runner_states

  def list(%Account{id: account_id}) do
    Repo.all(from i in Image, where: i.account_id == ^account_id and is_nil(i.replaces_id), order_by: i.name)
  end

  @doc """
  The account's runner profiles and agent environments that select each image,
  keyed by image ID, as `%{kind: :runner_profile | :agent_environment, name: name}`.
  """
  def references(%Account{id: account_id}), do: references_where(account_id, nil)

  @doc "The runner profiles and agent environments that use `image`, as `references/1` lists them."
  def references_of(%Image{account_id: account_id, id: id}), do: account_id |> references_where(id) |> Map.get(id, [])

  @doc "Why `references` keep their image from being deleted, naming each of them."
  def in_use_message(references) do
    names =
      Enum.map_join(references, ", ", fn
        %{kind: :runner_profile, name: name} -> "runner profile #{name}"
        %{kind: :agent_environment, name: name} -> "agent environment #{name}"
      end)

    "The image is in use by #{names}. Point them at another image first."
  end

  defp image_filter(nil), do: true
  defp image_filter(image_id), do: dynamic([r], r.account_image_id == ^image_id)

  defp references_where(account_id, image_id) do
    profiles =
      Repo.all(
        from p in Profile,
          where: p.account_id == ^account_id and not is_nil(p.account_image_id),
          where: ^image_filter(image_id),
          select: {p.account_image_id, %{kind: :runner_profile, id: p.id, name: p.name}}
      )

    environments =
      Repo.all(
        from e in AgentEnvironment,
          where: e.account_id == ^account_id and not is_nil(e.account_image_id),
          where: ^image_filter(image_id),
          select: {e.account_image_id, %{kind: :agent_environment, id: e.id, name: e.name}}
      )

    profiles
    |> Enum.concat(environments)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.new(fn {id, refs} -> {id, Enum.sort_by(refs, &{&1.kind, &1.name})} end)
  end

  @doc """
  Replaces image `id`'s source with `attrs`' `source` and builds it. The new
  source builds as a candidate next to the image, which keeps running its
  current source until the candidate converts (`record_conversion!/1`); a
  failed build leaves the image as it was. Starting another update replaces
  a pending one that is not building.

  An image that never converted runs nothing yet, so it takes the new source
  in place and builds it, which also retries a failed first build. The edit
  stays when the build cannot start, leaving the image registered.

  It logs `subject`, who asked, since the new source runs in the account's
  jobs and sessions.
  """
  def update_source(%Account{id: account_id} = account, id, attrs, subject) do
    with {:ok, image} <- get(account, id) do
      if unbuilt?(image),
        do: rebuild_in_place(account, image, attrs, subject),
        else: update_with_candidate(account, account_id, image, attrs, subject)
    end
  end

  @doc "Whether `image` has not converted yet: registered, or failed on its first build."
  def unbuilt?(%Image{state: state, artifact: artifact}), do: state in ["registered", "failed"] and is_nil(artifact)

  defp rebuild_in_place(account, image, attrs, subject) do
    # A first build has nothing to compare with, so a digest source builds as is.
    {source, dockerfile} =
      case new_source(image, attrs) do
        {nil, nil} -> {image.source, nil}
        new -> new
      end

    changeset =
      image
      |> pinned_changeset(%{source: source, dockerfile: dockerfile})
      |> Changeset.change(state: "registered", build_error: nil, build_message: nil)

    with {:ok, edited} <- Repo.update(changeset),
         {:ok, _built} = built <- Builds.request(account, image.id, subject) do
      log_update(account, image, edited, subject)
      built
    end
  end

  defp log_update(account, image, updated, subject) do
    Audit.record!(account.id, "updated", "account_image", image.id, subject, %{
      "before" => image_metadata(image),
      "after" => image_metadata(updated)
    })

    Logger.info(
      "images: update of image #{image.id} of account #{account.id} to " <>
        "#{updated.source || "its Dockerfile"} by #{Tuist.Sandboxes.guest_actor(subject, nil)}"
    )
  end

  defp update_with_candidate(account, account_id, image, attrs, subject) do
    with {:ok, candidate} <- insert_candidate(image, account_id, attrs) do
      case Builds.request(account, candidate.id, subject) do
        {:ok, _candidate} ->
          log_update(account, image, candidate, subject)
          {:ok, image}

        {:error, reason} ->
          Repo.delete_all(from i in Image, where: i.id == ^candidate.id and i.state == "registered")
          {:error, reason}
      end
    end
  end

  defp insert_candidate(image, account_id, attrs) do
    changeset = candidate_changeset(image, account_id, attrs)

    if changeset.valid? do
      Repo.transaction(fn ->
        Repo.one!(from a in Account, where: a.id == ^account_id, lock: "FOR UPDATE")
        current = Repo.one(from i in Image, where: i.id == ^image.id, lock: "FOR UPDATE")
        pending = Repo.one(from i in Image, where: i.replaces_id == ^image.id)

        cond do
          is_nil(current) -> Repo.rollback(:not_found)
          building?(current) or building?(pending) -> Repo.rollback(:build_in_progress)
          true -> delete_pending(pending)
        end

        case Repo.insert(changeset) do
          {:ok, candidate} -> candidate
          {:error, changeset} -> Repo.rollback(changeset)
        end
      end)
    else
      {:error, changeset}
    end
  end

  # Without either, an image registered by tag resolves its tag again, and
  # one built from a Dockerfile builds it again, picking up newer bases.
  defp new_source(image, attrs) do
    source = blank_to_nil(attrs["source"] || attrs[:source])
    dockerfile = blank_to_nil(attrs["dockerfile"] || attrs[:dockerfile])

    if is_nil(source) and is_nil(dockerfile),
      do: {if(is_nil(image.dockerfile), do: image.source_ref), image.dockerfile},
      else: {source, dockerfile}
  end

  defp candidate_changeset(image, account_id, attrs) do
    {source, dockerfile} = new_source(image, attrs)

    changeset =
      pinned_changeset(%Image{account_id: account_id, replaces_id: image.id}, %{
        name: image.name,
        source: source,
        dockerfile: dockerfile,
        target_platform: image.target_platform
      })

    if is_nil(dockerfile) and Changeset.get_field(changeset, :source) == image.source,
      do: Changeset.add_error(changeset, :source, "is already this image's source"),
      else: changeset
  end

  defp blank_to_nil(value) when value in [nil, ""], do: nil
  defp blank_to_nil(value), do: value

  # Resolves a tag source to its digest before the changeset validates it, so
  # no registry request runs inside the transactions that lock the account.
  # A tag that does not resolve is the source's only error.
  defp pinned_changeset(image, attrs) do
    attrs = Map.new(attrs, fn {key, value} -> {to_string(key), value} end)

    case Reference.pin(attrs["source"]) do
      {:ok, %{source: source, source_ref: ref}} ->
        Image.changeset(image, Map.merge(attrs, %{"source" => source, "source_ref" => ref}))

      {:error, message} ->
        changeset = Image.changeset(image, attrs)
        %{changeset | valid?: false, errors: [{:source, {message, []}} | Keyword.delete(changeset.errors, :source)]}
    end
  end

  defp building?(%Image{state: state}), do: state in ["queued", "building"]
  defp building?(nil), do: false

  defp delete_pending(nil), do: :ok
  defp delete_pending(pending), do: Repo.delete!(pending)

  @doc "Each of the account's images' pending update, keyed by image ID."
  def pending_updates(%Account{id: account_id}) do
    from(i in Image, where: i.account_id == ^account_id and not is_nil(i.replaces_id))
    |> Repo.all()
    |> Map.new(&{&1.replaces_id, &1})
  end

  @doc "The image's pending update: the candidate building or that failed to build its new source."
  def pending_update(%Image{id: id}), do: Repo.one(from i in Image, where: i.replaces_id == ^id)

  @doc """
  Records the conversion of image `id`, which `Tuist.Images.Builds` just
  marked converted, inside that transaction. An image records the version it
  now runs; an update's candidate replaces its image's source and artifact,
  moves the agent environments that select the image to its template, and
  goes. Runner profiles read the image's source when they queue a job, so
  their next job runs it.
  """
  def record_conversion!(id) do
    case Repo.one(from i in Image, where: i.id == ^id, lock: "FOR UPDATE") do
      %Image{replaces_id: nil} = image -> insert_version!(image)
      %Image{} = candidate -> promote!(candidate)
      nil -> :ok
    end
  end

  defp promote!(candidate) do
    case Repo.one(from i in Image, where: i.id == ^candidate.replaces_id, lock: "FOR UPDATE") do
      nil ->
        :ok

      image ->
        now = DateTime.utc_now(:second)
        Repo.delete!(candidate)

        image =
          image
          |> Changeset.change(
            source: candidate.source,
            source_ref: candidate.source_ref,
            dockerfile: candidate.dockerfile,
            artifact: candidate.artifact,
            build_id: candidate.build_id,
            build_requested_at: candidate.build_requested_at,
            state: "converted",
            build_error: nil,
            build_message: nil,
            updated_at: now
          )
          |> Repo.update!()

        Repo.update_all(from(e in AgentEnvironment, where: e.account_image_id == ^image.id),
          set: [template: sandbox_template(image), updated_at: now]
        )

        insert_version!(image)
    end
  end

  defp insert_version!(image) do
    Repo.insert!(
      %Version{
        image_id: image.id,
        account_id: image.account_id,
        source: image.source,
        sandbox_template: sandbox_template(image),
        build_id: image.build_id,
        inserted_at: DateTime.utc_now(:second)
      },
      on_conflict: :nothing,
      conflict_target: :build_id
    )
  end

  @doc "The sources the image ran, newest first."
  def versions(%Image{id: id}) do
    Repo.all(from v in Version, where: v.image_id == ^id, order_by: [desc: v.inserted_at, desc: v.id])
  end

  @doc """
  The runner jobs and sandboxes that ran the image on each of the last `days`
  days (UTC), oldest first, as `%{date: date, jobs: n, sandboxes: n}`. Jobs
  count by the source they ran and sandboxes by the template they booted, so
  every version counts.
  """
  def usage(%Image{} = image, days \\ 14) do
    today = Date.utc_today()
    usage_between(image, Date.add(today, 1 - days), today)
  end

  @doc """
  The runner jobs and sandboxes started from any of the image's versions on
  each UTC day from `first` to `last`, both included.
  """
  def usage_between(%Image{} = image, %Date{} = first, %Date{} = last) do
    since = DateTime.new!(first, ~T[00:00:00], "Etc/UTC")
    until = DateTime.new!(Date.add(last, 1), ~T[00:00:00], "Etc/UTC")
    jobs = daily_jobs(image, since, until)
    sandboxes = daily_sandboxes(image, since, until)

    for date <- Date.range(first, last) do
      %{date: date, jobs: Map.get(jobs, date, 0), sandboxes: Map.get(sandboxes, date, 0)}
    end
  end

  defp daily_jobs(%Image{id: id, account_id: account_id}, since, until) do
    Map.new(
      Repo.all(
        from j in WorkflowJob,
          where:
            j.account_id == ^account_id and not is_nil(j.runner_image) and j.inserted_at >= ^since and
              j.inserted_at < ^until and
              j.runner_image in subquery(from v in Version, where: v.image_id == ^id, select: v.source),
          group_by: fragment("(? AT TIME ZONE 'UTC')::date", j.inserted_at),
          select: {fragment("(? AT TIME ZONE 'UTC')::date", j.inserted_at), count()}
      )
    )
  end

  defp daily_sandboxes(%Image{id: id, account_id: account_id}, since, until) do
    Map.new(
      Repo.all(
        from s in Sandbox,
          where:
            s.account_id == ^account_id and like(s.template, "img-%") and s.inserted_at >= ^since and
              s.inserted_at < ^until and
              s.template in subquery(
                from v in Version,
                  where: v.image_id == ^id and not is_nil(v.sandbox_template),
                  select: v.sandbox_template
              ),
          group_by: fragment("(? AT TIME ZONE 'UTC')::date", s.inserted_at),
          select: {fragment("(? AT TIME ZONE 'UTC')::date", s.inserted_at), count()}
      )
    )
  end

  @usage_max_days 90

  @doc "The longest window, in days, `usage_summary/2` reports."
  def usage_max_days, do: @usage_max_days

  @doc """
  When a runner job or sandbox last ran any of the image's versions, or nil
  when none has.
  """
  def last_used_at(%Image{id: id, account_id: account_id}) do
    job =
      Repo.one(
        from j in WorkflowJob,
          where:
            j.account_id == ^account_id and not is_nil(j.runner_image) and
              j.runner_image in subquery(from v in Version, where: v.image_id == ^id, select: v.source),
          select: max(j.inserted_at)
      )

    sandbox =
      Repo.one(
        from s in Sandbox,
          where:
            s.account_id == ^account_id and like(s.template, "img-%") and
              s.template in subquery(
                from v in Version,
                  where: v.image_id == ^id and not is_nil(v.sandbox_template),
                  select: v.sandbox_template
              ),
          select: max(s.inserted_at)
      )

    [job, sandbox] |> Enum.reject(&is_nil/1) |> Enum.max(DateTime, fn -> nil end)
  end

  @doc "The image's usage over the last `days` days (1 to 90), as the API and MCP return it."
  def usage_summary(%Image{} = image, days) when days in 1..@usage_max_days do
    daily = usage(image, days)
    last_used_at = last_used_at(image)

    %{
      days: days,
      jobs: daily |> Enum.map(& &1.jobs) |> Enum.sum(),
      sandboxes: daily |> Enum.map(& &1.sandboxes) |> Enum.sum(),
      last_used_at: last_used_at && DateTime.to_iso8601(last_used_at),
      daily: Enum.map(daily, &%{&1 | date: Date.to_iso8601(&1.date)})
    }
  end

  @doc """
  The image's versions, newest first, as the API and MCP return them. The
  current one is the source the image runs now.
  """
  def serialize_versions(%Image{} = image) do
    current = if image.state in ["converted", "expired"], do: image.build_id

    image
    |> versions()
    |> Enum.map(fn version ->
      %{
        id: version.id,
        source: version.source,
        sandbox_template: version.sandbox_template,
        build_id: version.build_id,
        current: not is_nil(current) and version.build_id == current,
        converted_at: DateTime.to_iso8601(version.inserted_at)
      }
    end)
  end

  def get(%Account{id: account_id}, id) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %Image{replaces_id: nil} = image <- Repo.get_by(Image, account_id: account_id, id: id) do
      {:ok, image}
    else
      _ -> {:error, :not_found}
    end
  end

  def register(%Account{id: account_id}, attrs, actor \\ nil) do
    changeset = pinned_changeset(%Image{account_id: account_id}, attrs)

    if changeset.valid? do
      Repo.transaction(fn ->
        # Serialize the cap and name reservation across web replicas. No external
        # work is performed while holding this account lock.
        Repo.one!(from a in Account, where: a.id == ^account_id, lock: "FOR UPDATE")
        name = Changeset.get_field(changeset, :name)
        source = Changeset.get_field(changeset, :source)
        dockerfile = Changeset.get_field(changeset, :dockerfile)

        case Repo.one(from i in Image, where: i.account_id == ^account_id and i.name == ^name and is_nil(i.replaces_id)) do
          # Registering again is idempotent: the same Dockerfile, or the same
          # source for an image that has none.
          %Image{dockerfile: ^dockerfile} = image when is_binary(dockerfile) ->
            image

          %Image{source: ^source, dockerfile: nil} = image when is_nil(dockerfile) ->
            image

          %Image{} ->
            Repo.rollback(Changeset.add_error(changeset, :name, "already refers to a different source"))

          nil ->
            image = insert_under_limit(changeset, account_id)
            Audit.record!(account_id, "registered", "account_image", image.id, actor, image_metadata(image))
            image
        end
      end)
    else
      {:error, changeset}
    end
  end

  defp insert_under_limit(changeset, account_id) do
    if Repo.aggregate(from(i in Image, where: i.account_id == ^account_id and is_nil(i.replaces_id)), :count) >=
         @max_per_account do
      Repo.rollback(Changeset.add_error(changeset, :name, "cannot exceed #{@max_per_account} images per account"))
    end

    case Repo.insert(changeset) do
      {:ok, image} -> image
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end

  defp current_image(account_id, id),
    do: Repo.one(from i in Image, where: i.account_id == ^account_id and i.id == ^id and is_nil(i.replaces_id))

  def delete(%Account{id: account_id}, id, actor \\ nil) do
    case Ecto.UUID.cast(id) do
      {:ok, id} ->
        result =
          Repo.transaction(fn ->
            Repo.one!(from a in Account, where: a.id == ^account_id, lock: "FOR UPDATE")

            image = current_image(account_id, id)

            # Deleting an image also deletes its pending update, so neither
            # may be building.
            cond do
              is_nil(image) ->
                Repo.rollback(:not_found)

              building?(image) or building?(pending_update(image)) ->
                Repo.rollback(:build_in_progress)

              true ->
                image = delete_unused!(image)
                Audit.record!(account_id, "deleted", "account_image", image.id, actor, image_metadata(image))
                image
            end
          end)

        case result do
          {:ok, _} -> :ok
          error -> error
        end

      _ ->
        {:error, :not_found}
    end
  end

  @doc false
  # The Dockerfile itself is the customer's; its digest identifies it.
  def image_metadata(%Image{} = image) do
    %{
      "name" => image.name,
      "source" => image.source,
      "dockerfile_sha256" => image.dockerfile && Base.encode16(:crypto.hash(:sha256, image.dockerfile), case: :lower)
    }
  end

  # A runner profile or agent environment that runs the image keeps it: its
  # jobs or sessions would otherwise have no image to run. The foreign keys
  # settle one that selects the image concurrently with this delete.
  defp delete_unused!(%Image{id: id} = image) do
    if Repo.exists?(from p in Profile, where: p.account_image_id == ^id) or
         Repo.exists?(from e in AgentEnvironment, where: e.account_image_id == ^id),
       do: Repo.rollback(:in_use)

    image
    |> Changeset.change()
    |> Changeset.foreign_key_constraint(:id, name: :runner_profiles_account_image_id_fkey)
    |> Changeset.foreign_key_constraint(:id, name: :sandbox_agent_environments_account_image_id_fkey)
    |> Repo.delete()
    |> case do
      {:ok, image} ->
        if Registry.configured?(), do: image |> RegistryCleanupWorker.for_image() |> Oban.insert!()
        image

      {:error, _changeset} ->
        Repo.rollback(:in_use)
    end
  end
end
