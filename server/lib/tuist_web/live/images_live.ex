defmodule TuistWeb.ImagesLive do
  @moduledoc false
  use TuistWeb, :live_view
  use Noora

  import Noora.Filter

  alias Noora.Filter
  alias Phoenix.LiveView.JS
  alias Tuist.Authorization
  alias Tuist.FeatureFlags
  alias Tuist.Images
  alias Tuist.Images.Builds
  alias Tuist.Utilities.DateFormatter
  alias TuistWeb.Errors.NotFoundError
  alias TuistWeb.Helpers.DatePicker

  # The tables' Status filter options and the states each matches.
  @status_filters %{
    "ready" => ["converted"],
    "building" => ["queued", "building"],
    "not_built" => ["registered"],
    "failed" => ["failed"],
    "expired" => ["expired"]
  }
  @build_status_filters %{
    "building" => ["queued", "building", "converting"],
    "ready" => ["converted"],
    "failed" => ["failed"]
  }
  @sort_columns ~w(name status updated)

  @register_modal_id "register-image-modal"
  @update_modal_id "update-image-modal"
  @refresh_ms 5_000

  @impl true
  def mount(_params, _session, %{assigns: %{selected_account: account, current_user: user}} = socket) do
    if not enabled?(user, account), do: raise(NotFoundError)

    # The app layout renders no flashes, so one left over from another page,
    # such as the sign-up's "Account created successfully!", would otherwise
    # surface here. This page only shows the errors its own events raise.
    {:ok,
     socket
     |> clear_flash()
     |> assign(
       head_title: "#{dgettext("dashboard_account", "Images")} · #{account.name} · Tuist",
       register_modal_id: @register_modal_id,
       update_modal_id: @update_modal_id,
       refresh_scheduled: false,
       selected: nil,
       pending: nil,
       usage: [],
       previous_usage: [],
       last_used_at: nil,
       usage_metric: "jobs",
       versions: [],
       selected_references: []
     )
     |> reset_form()
     |> reset_update_form()}
  end

  @doc "Whether the account's Images pages are available to `user`."
  def enabled?(user, account),
    do:
      FeatureFlags.account_images_enabled?(account) and
        Authorization.authorize(:account_images_update, user, account) == :ok

  @impl true
  def handle_params(params, uri, socket) do
    %{preset: preset, period: period} = usage_period(params)
    # The images list and an image's Builds tab each filter their own table.
    available_filters = if params["id"], do: build_filters(), else: image_filters()

    {:noreply,
     socket
     |> assign(
       selected_id: params["id"],
       build_id: params["build_id"],
       params: Map.drop(params, ["account_handle", "id", "build_id"]),
       selected_tab: selected_tab(params),
       list_search: String.slice(params["search"] || "", 0, 200),
       uri: URI.parse(uri),
       available_filters: available_filters,
       active_filters: Filter.Operations.decode_filters_from_query(params, available_filters),
       list_sort_by: if(params["sort_by"] in @sort_columns, do: params["sort_by"], else: "updated"),
       list_sort_order: list_sort_order(params),
       analytics_preset: preset,
       analytics_period: period
     )
     |> load()}
  end

  # The image page has Versions and Builds tabs; a build's page has a Log tab.
  defp selected_tab(%{"build_id" => _, "tab" => "log"}), do: "log"
  defp selected_tab(%{"build_id" => _}), do: "overview"
  defp selected_tab(%{"tab" => tab}) when tab in ["versions", "builds"], do: tab
  defp selected_tab(_params), do: "overview"

  # Usage is counted per UTC day for up to the last 90 days, the window
  # `Images.usage_summary/2` also allows.
  defp usage_period(params) do
    defaults = [default_preset: "last-30-days", default_days: 30]

    params =
      if params["analytics-date-range"] in ["last-7-days", "last-30-days", "last-90-days", "custom"],
        do: params,
        else: Map.delete(params, "analytics-date-range")

    %{period: {start, finish}} = selection = DatePicker.date_picker_params(params, "analytics", defaults)
    now = DateTime.truncate(DateTime.utc_now(), :second)
    earliest = DateTime.add(now, -Images.usage_max_days(), :day)

    if DateTime.before?(start, finish) and not DateTime.before?(start, earliest) and not DateTime.after?(finish, now),
      do: selection,
      else: DatePicker.date_picker_params(%{}, "analytics", defaults)
  end

  defp list_sort_order(params) do
    cond do
      params["sort_order"] in ["asc", "desc"] -> params["sort_order"]
      params["sort_by"] in ["name", "status"] -> "asc"
      true -> "desc"
    end
  end

  # `Filter.Operations` decodes `uri.query` itself, which raises on a URL without one.
  defp decoded_query(%{assigns: %{uri: %URI{query: nil}}}), do: %{}
  defp decoded_query(%{assigns: %{uri: %URI{query: query}}}), do: URI.decode_query(query)

  defp current_path(%{assigns: %{uri: uri}}, params) when params == %{}, do: uri.path
  defp current_path(%{assigns: %{uri: uri}}, params), do: "#{uri.path}?#{URI.encode_query(params)}"

  defp image_filters do
    [
      status_filter(Map.keys(@status_filters), %{
        "ready" => dgettext("dashboard_account", "Ready"),
        "building" => dgettext("dashboard_account", "Building"),
        "not_built" => dgettext("dashboard_account", "Not built"),
        "failed" => dgettext("dashboard_account", "Failed"),
        "expired" => dgettext("dashboard_account", "Expired")
      })
    ]
  end

  defp build_filters do
    [
      status_filter(Map.keys(@build_status_filters), %{
        "building" => dgettext("dashboard_account", "Building"),
        "ready" => dgettext("dashboard_account", "Ready"),
        "failed" => dgettext("dashboard_account", "Failed")
      }),
      %Filter.Filter{
        id: "type",
        field: :type,
        display_name: dgettext("dashboard_account", "Type"),
        searchable: false,
        type: :option,
        options: ["build", "update"],
        options_display_names: %{
          "build" => dgettext("dashboard_account", "Build"),
          "update" => dgettext("dashboard_account", "Update")
        },
        operator: :==,
        value: nil
      }
    ]
  end

  defp status_filter(options, names) do
    %Filter.Filter{
      id: "status",
      field: :status,
      display_name: dgettext("dashboard_account", "Status"),
      searchable: false,
      type: :option,
      options: Enum.sort(options),
      options_display_names: names,
      operator: :==,
      value: nil
    }
  end

  # Whether `value` passes every active filter; `match` maps a filter's id
  # and chosen option to whether the row matches it.
  defp passes_filters?(filters, match) do
    Enum.all?(filters, fn
      %{value: nil} -> true
      %{operator: :!=} = filter -> not match.(filter.id, filter.value)
      filter -> match.(filter.id, filter.value)
    end)
  end

  @impl true
  def handle_info(:refresh, socket), do: {:noreply, socket |> assign(:refresh_scheduled, false) |> load()}

  @impl true
  def handle_event("search", %{"search" => search}, %{assigns: %{selected_account: account}} = socket) do
    params = Map.put(socket.assigns.params, "search", search)
    {:noreply, push_patch(socket, to: ~p"/#{account.name}/images?#{params}", replace: true)}
  end

  def handle_event("add_filter", %{"value" => filter_id}, socket) do
    params = Filter.Operations.add_filter_to_query(filter_id, socket, decoded_query(socket))

    {:noreply,
     socket
     |> push_patch(to: current_path(socket, params))
     |> push_event("open-dropdown", %{id: "filter-#{filter_id}-value-dropdown"})
     |> push_event("open-popover", %{id: "filter-#{filter_id}-value-popover"})}
  end

  def handle_event("update_filter", params, socket) do
    params = Filter.Operations.update_filters_in_query(params, socket, decoded_query(socket))

    {:noreply,
     socket
     |> push_patch(to: current_path(socket, params))
     |> push_event("close-dropdown", %{id: "all", all: true})
     |> push_event("close-popover", %{id: "all", all: true})}
  end

  # A form change, rather than keyup, so pasted and autofilled values arrive too.
  def handle_event("update_form", params, socket) do
    {:noreply,
     assign(socket,
       form_name: Map.get(params, "name", socket.assigns.form_name),
       form_source: Map.get(params, "source", socket.assigns.form_source),
       form_dockerfile: Map.get(params, "dockerfile", socket.assigns.form_dockerfile),
       form_error: nil
     )}
  end

  def handle_event("select_usage_metric", %{"widget" => metric}, socket) when metric in ["jobs", "sandboxes"],
    do: {:noreply, assign(socket, :usage_metric, metric)}

  def handle_event(
        "analytics_period_changed",
        %{"value" => %{"start" => start_date, "end" => end_date}, "preset" => preset},
        %{assigns: %{selected_account: account, selected: %{id: id}}} = socket
      ) do
    params =
      socket.assigns.params
      |> Map.drop(["analytics-start-date", "analytics-end-date"])
      |> Map.put("analytics-date-range", preset)

    params =
      if preset == "custom",
        do: Map.merge(params, %{"analytics-start-date" => start_date, "analytics-end-date" => end_date}),
        else: params

    {:noreply, push_patch(socket, to: ~p"/#{account.name}/images/#{id}?#{params}")}
  end

  def handle_event("select_form_kind", %{"kind" => kind}, socket) when kind in ["source", "dockerfile"],
    do: {:noreply, assign(socket, form_kind: kind, form_error: nil)}

  def handle_event("update_source_form", params, socket),
    do:
      {:noreply,
       assign(socket,
         update_source: Map.get(params, "source", socket.assigns.update_source),
         update_dockerfile: Map.get(params, "dockerfile", socket.assigns.update_dockerfile),
         update_error: nil
       )}

  def handle_event("update_modal_open_change", %{"open" => false}, socket), do: {:noreply, reset_update_form(socket)}
  # The editor opens on the current Dockerfile, so an edit starts from it.
  def handle_event("update_modal_open_change", _params, socket),
    do: {:noreply, assign(socket, :update_dockerfile, socket.assigns.selected.dockerfile || "")}

  def handle_event("dismiss_update", _params, socket),
    do: {:noreply, socket |> reset_update_form() |> push_event("close-modal", %{id: @update_modal_id})}

  def handle_event("update_source", params, %{assigns: %{selected: %{id: id}}} = socket) do
    socket =
      assign(socket,
        update_source: Map.get(params, "source", socket.assigns.update_source),
        update_dockerfile: Map.get(params, "dockerfile", socket.assigns.update_dockerfile)
      )

    # An image built from a Dockerfile takes a new Dockerfile, or builds its
    # own again when the field is left empty; any other image takes a source.
    attrs =
      if socket.assigns.selected.dockerfile,
        do: %{dockerfile: blank_to_nil(socket.assigns.update_dockerfile)},
        else: %{source: String.trim(socket.assigns.update_source)}

    with_authorized(socket, fn account ->
      case Images.update_source(account, id, attrs, socket.assigns.current_user) do
        {:ok, _image} ->
          {:noreply,
           socket
           |> reset_update_form()
           |> push_event("close-modal", %{id: @update_modal_id})
           |> push_patch(to: build_tab_path(socket))}

        {:error, %Ecto.Changeset{} = changeset} ->
          {:noreply, assign(socket, :update_error, Images.registration_error_message(changeset))}

        {:error, :build_in_progress} ->
          {:noreply,
           assign(socket, :update_error, dgettext("dashboard_account", "Another image of this account is building."))}

        {:error, :builds_disabled} ->
          {:noreply, assign(socket, :update_error, dgettext("dashboard_account", "Image builds are not enabled."))}

        {:error, :not_found} ->
          {:noreply, push_navigate(socket, to: ~p"/#{account.name}/images")}
      end
    end)
  end

  def handle_event("register_modal_open_change", %{"open" => false}, socket), do: {:noreply, reset_form(socket)}
  def handle_event("register_modal_open_change", _params, socket), do: {:noreply, socket}

  def handle_event("dismiss_register", _params, socket),
    do: {:noreply, socket |> reset_form() |> push_event("close-modal", %{id: @register_modal_id})}

  # The submitted form carries both fields; a click without them uses the
  # values the change events kept. Either way the form keeps them for a retry.
  def handle_event("register", params, socket) do
    socket =
      assign(socket,
        form_name: Map.get(params, "name", socket.assigns.form_name),
        form_source: Map.get(params, "source", socket.assigns.form_source),
        form_dockerfile: Map.get(params, "dockerfile", socket.assigns.form_dockerfile)
      )

    with_authorized(socket, fn account ->
      name = String.trim(socket.assigns.form_name)

      attrs =
        if socket.assigns.form_kind == "dockerfile",
          do: %{name: name, dockerfile: blank_to_nil(socket.assigns.form_dockerfile)},
          else: %{name: name, source: String.trim(socket.assigns.form_source)}

      case Images.register(account, attrs, socket.assigns.current_user) do
        {:ok, image} ->
          {:noreply,
           socket
           |> reset_form()
           |> push_event("close-modal", %{id: @register_modal_id})
           |> push_navigate(to: ~p"/#{account.name}/images/#{image.id}")}

        {:error, changeset} ->
          {:noreply, assign(socket, :form_error, Images.registration_error_message(changeset))}
      end
    end)
  end

  def handle_event("build", _params, %{assigns: %{selected: %{id: id}}} = socket) do
    with_authorized(socket, fn account ->
      socket =
        case Builds.request(account, id, socket.assigns.current_user) do
          {:ok, _image} ->
            push_patch(socket, to: build_tab_path(socket))

          {:error, :build_in_progress} ->
            put_flash(socket, :error, dgettext("dashboard_account", "Another image of this account is building."))

          {:error, :builds_disabled} ->
            put_flash(socket, :error, dgettext("dashboard_account", "Image builds are not enabled."))

          {:error, _reason} ->
            put_flash(socket, :error, dgettext("dashboard_account", "Could not start the build. Please retry."))
        end

      {:noreply, load(socket)}
    end)
  end

  def handle_event("dismiss_delete", _params, socket),
    do: {:noreply, push_event(socket, "close-modal", %{id: "delete-image-modal"})}

  def handle_event("delete", _params, %{assigns: %{selected: %{id: id}}} = socket) do
    with_authorized(socket, fn account ->
      case Images.delete(account, id, socket.assigns.current_user) do
        result when result in [:ok, {:error, :not_found}] ->
          {:noreply, push_navigate(socket, to: ~p"/#{account.name}/images")}

        {:error, :in_use} ->
          {:noreply,
           socket
           |> put_flash(
             :error,
             dgettext("dashboard_account", "Remove the image from the profiles and environments that use it first.")
           )
           |> load()}

        {:error, :build_in_progress} ->
          {:noreply,
           socket
           |> put_flash(:error, dgettext("dashboard_account", "Wait for the build to finish before deleting it."))
           |> load()}
      end
    end)
  end

  # Every mutation reloads the account's current permission and flag.
  defp with_authorized(%{assigns: %{selected_account: account, current_user: user}} = socket, fun) do
    if enabled?(user, account),
      do: fun.(account),
      else:
        {:noreply,
         put_flash(socket, :error, dgettext("dashboard_account", "You are not authorized to perform this action."))}
  end

  defp load(%{assigns: %{selected_account: account, selected_id: selected_id}} = socket) do
    images = Images.list(account)
    references = Images.references(account)

    selected =
      if selected_id do
        case Images.get(account, selected_id) do
          {:ok, image} -> image
          {:error, :not_found} -> raise NotFoundError
        end
      end

    socket
    |> assign(images: images, references: references, selected: selected)
    |> assign(detail_assigns(socket, references, selected))
    |> assign(:head_title, head_title(account, selected))
    |> schedule_refresh()
  end

  defp detail_assigns(_socket, _references, nil),
    do: [
      pending: nil,
      usage: [],
      previous_usage: [],
      last_used_at: nil,
      versions: [],
      selected_references: [],
      builds: [],
      build: nil,
      build_log: nil
    ]

  defp detail_assigns(socket, references, selected) do
    {usage, previous_usage} = usage(selected, socket.assigns.analytics_period)
    pending = Images.pending_update(selected)
    builds = Builds.list(selected)
    build = selected_build(builds, socket.assigns.build_id)

    [
      pending: pending,
      usage: usage,
      previous_usage: previous_usage,
      last_used_at: Images.last_used_at(selected),
      versions: building_version(pending) ++ Images.serialize_versions(selected),
      selected_references: Map.get(references, selected.id, []),
      builds: builds,
      build: build,
      # Only the Log tab reads the log, which comes live from the build's Pod while it runs.
      build_log: if(build && socket.assigns.selected_tab == "log", do: Builds.log(build))
    ]
  end

  # The build page shows the build its URL names; the image pages show none.
  defp selected_build(_builds, nil), do: nil

  defp selected_build(builds, build_id) do
    Enum.find(builds, &(&1.build_id == build_id)) || raise NotFoundError
  end

  # A new build opens on the Builds tab, whose newest row is that build.
  defp build_tab_path(%{assigns: %{selected_account: account, selected: selected}}),
    do: ~p"/#{account.name}/images/#{selected.id}?tab=builds"

  def build_path(account, image, build_id), do: ~p"/#{account.name}/images/#{image.id}/builds/#{build_id}"

  @doc "A build's short name: the first block of its ID, like a commit's short hash."
  def build_short_id(build), do: build.build_id |> String.split("-") |> hd()

  def build_state_label("queued"), do: dgettext("dashboard_account", "Queued")
  def build_state_label("building"), do: dgettext("dashboard_account", "Building the Dockerfile")
  def build_state_label("converting"), do: dgettext("dashboard_account", "Converting")
  def build_state_label("converted"), do: dgettext("dashboard_account", "Ready")
  def build_state_label("failed"), do: dgettext("dashboard_account", "Failed")

  def build_state_status("converted"), do: "success"
  def build_state_status("failed"), do: "error"
  def build_state_status(_state), do: "in_progress"

  def build_state_color("converted"), do: "success"
  def build_state_color("failed"), do: "destructive"
  def build_state_color(_state), do: "information"

  def build_kind_label("update"), do: dgettext("dashboard_account", "Update")
  def build_kind_label(_kind), do: dgettext("dashboard_account", "Build")

  def build_built_from(build) do
    cond do
      build.dockerfile -> dgettext("dashboard_account", "Dockerfile")
      build.source -> short_source(build.source)
      true -> "–"
    end
  end

  def build_duration(%{finished_at: nil}), do: "–"

  def build_duration(%{requested_at: requested_at, finished_at: finished_at}),
    do: DateFormatter.format_duration_from_milliseconds(DateTime.diff(finished_at, requested_at, :millisecond))

  def empty_build_log(build) do
    cond do
      is_nil(build.dockerfile) ->
        dgettext(
          "dashboard_account",
          "Images from a public source have no build output: Tuist pulls the image and converts it to a sandbox template."
        )

      build.state in ["queued", "building", "converting"] and is_nil(build.source) ->
        dgettext("dashboard_account", "The output appears here once the build starts.")

      true ->
        dgettext("dashboard_account", "This build left no output.")
    end
  end

  # An update still building shows as the newest row of the versions table.
  defp building_version(pending) do
    if building?(pending),
      do: [
        %{
          id: "building",
          source: pending.source,
          current: false,
          building: true,
          converted_at: nil,
          build_id: pending.build_id
        }
      ],
      else: []
  end

  # The selected days and as many days just before them, for the widgets' trends.
  defp usage(image, {start, finish}) do
    first = DateTime.to_date(start)
    last = DateTime.to_date(finish)
    days = Date.diff(last, first) + 1
    all = Images.usage_between(image, Date.add(first, -days), last)
    {previous, current} = Enum.split(all, days)
    {current, previous}
  end

  # Poll while a build is pending; a build reaches converted or failed within
  # its deadline, after which the page stops polling.
  defp schedule_refresh(%{assigns: %{selected: selected, pending: pending, images: images}} = socket) do
    images = if selected, do: Enum.reject([selected, pending], &is_nil/1), else: images

    if connected?(socket) and not socket.assigns.refresh_scheduled and
         Enum.any?(images, &(&1.state in ["queued", "building"])) do
      Process.send_after(self(), :refresh, @refresh_ms)
      assign(socket, :refresh_scheduled, true)
    else
      socket
    end
  end

  defp head_title(account, nil), do: "#{dgettext("dashboard_account", "Images")} · #{account.name} · Tuist"

  defp head_title(account, image),
    do: "#{image.name} · #{dgettext("dashboard_account", "Images")} · #{account.name} · Tuist"

  defp reset_form(socket),
    do: assign(socket, form_kind: "source", form_name: "", form_source: "", form_dockerfile: "", form_error: nil)

  defp reset_update_form(socket), do: assign(socket, update_source: "", update_dockerfile: "", update_error: nil)

  defp blank_to_nil(value) when is_binary(value), do: if(String.trim(value) == "", do: nil, else: value)
  defp blank_to_nil(value), do: value

  def dockerfile_max_bytes, do: Images.dockerfile_max_bytes()

  @doc """
  The images the table shows: an account holds at most 20, so they are
  searched, filtered and sorted in memory.
  """
  def list_rows(assigns) do
    search = assigns.list_search |> String.trim() |> String.downcase()

    assigns.images
    |> Enum.filter(fn image ->
      (search == "" or String.contains?(String.downcase(image.name), search)) and
        passes_filters?(assigns.active_filters, fn "status", value -> image.state in @status_filters[value] end)
    end)
    |> Enum.sort_by(&sort_key(&1, assigns), sort_direction(assigns.list_sort_by, assigns.list_sort_order))
  end

  defp sort_key(image, %{list_sort_by: "name"}), do: image.name
  defp sort_key(image, %{list_sort_by: "status"}), do: {state_label(image.state), image.name}
  defp sort_key(image, %{list_sort_by: "updated"}), do: image.updated_at

  defp sort_direction("updated", order), do: {String.to_existing_atom(order), DateTime}
  defp sort_direction(_column, order), do: String.to_existing_atom(order)

  def list_sort_options do
    [
      {"name", dgettext("dashboard_account", "Name")},
      {"status", dgettext("dashboard_account", "Status")},
      {"updated", dgettext("dashboard_account", "Updated")}
    ]
  end

  @build_sort_columns ~w(started_at duration status)

  @doc "The builds the Builds tab shows: at most 20 per image, so filtered and sorted in memory."
  def build_rows(%{builds: builds, params: params, active_filters: filters}) do
    sort_by = build_sort_by(params)

    builds
    |> Enum.filter(fn build ->
      passes_filters?(filters, fn
        "status", value -> build.state in @build_status_filters[value]
        "type", value -> build.kind == value
      end)
    end)
    |> Enum.sort_by(&build_sort_key(&1, sort_by), build_sort_direction(sort_by, build_sort_order(params)))
  end

  def build_sort_by(params),
    do: if(params["build_sort_by"] in @build_sort_columns, do: params["build_sort_by"], else: "started_at")

  def build_sort_order(params) do
    cond do
      params["build_sort_order"] in ["asc", "desc"] -> params["build_sort_order"]
      build_sort_by(params) == "status" -> "asc"
      true -> "desc"
    end
  end

  # Unfinished builds have no duration yet; they sort as the longest.
  defp build_sort_key(build, "started_at"), do: build.requested_at
  defp build_sort_key(%{finished_at: nil}, "duration"), do: :infinity
  defp build_sort_key(build, "duration"), do: DateTime.diff(build.finished_at, build.requested_at)
  defp build_sort_key(build, "status"), do: {build_state_label(build.state), build.requested_at}

  defp build_sort_direction("started_at", order), do: {String.to_existing_atom(order), DateTime}
  defp build_sort_direction(_column, order), do: String.to_existing_atom(order)

  def build_sort_options do
    [
      {"started_at", dgettext("dashboard_account", "Started at")},
      {"duration", dgettext("dashboard_account", "Duration")},
      {"status", dgettext("dashboard_account", "Status")}
    ]
  end

  def builds_patch(%{selected_account: account, selected: image, params: params}, changes),
    do: ~p"/#{account.name}/images/#{image.id}?#{params |> Map.merge(changes) |> Map.put("tab", "builds")}"

  def build_sort_patch(%{params: params} = assigns, column) do
    order =
      if build_sort_by(params) == column,
        do: if(build_sort_order(params) == "asc", do: "desc", else: "asc"),
        else: build_sort_order(%{"build_sort_by" => column})

    builds_patch(assigns, %{"build_sort_by" => column, "build_sort_order" => order})
  end

  def option_label(options, value), do: options |> List.keyfind(value, 0) |> elem(1)

  def list_patch(assigns, changes) do
    params = Map.merge(assigns.params, changes)
    ~p"/#{assigns.selected_account.name}/images?#{params}"
  end

  # A header click flips the order of the current column, else starts a column at its default.
  def sort_patch(assigns, column) do
    order =
      if assigns.list_sort_by == column,
        do: if(assigns.list_sort_order == "asc", do: "desc", else: "asc"),
        else: list_sort_order(%{"sort_by" => column})

    list_patch(assigns, %{"sort_by" => column, "sort_order" => order})
  end

  def state_label("registered"), do: dgettext("dashboard_account", "Not built")
  def state_label("queued"), do: dgettext("dashboard_account", "Queued")
  def state_label("building"), do: dgettext("dashboard_account", "Building")
  def state_label("converted"), do: dgettext("dashboard_account", "Ready")
  def state_label("failed"), do: dgettext("dashboard_account", "Failed")
  def state_label("expired"), do: dgettext("dashboard_account", "Expired")

  def state_status("registered"), do: "disabled"
  def state_status(state) when state in ["queued", "building"], do: "in_progress"
  def state_status("converted"), do: "success"
  def state_status("failed"), do: "error"
  def state_status("expired"), do: "warning"

  def buildable?(%{state: state}), do: state == "registered"

  def deletable?(image, pending), do: not building?(image) and not building?(pending)

  @doc "An image takes a new source unless it or its update is building; before it converted, in place."
  def updatable?(image, pending), do: deletable?(image, pending)

  def building?(%{state: state}), do: state in ["queued", "building"]
  def building?(nil), do: false

  # The stored message comes first; the code explains failures the builder
  # could not describe itself.
  def failure_explanation(%{build_message: message}) when is_binary(message) and message != "", do: message

  def failure_explanation(%{build_error: "build_deadline_exceeded"}),
    do: dgettext("dashboard_account", "The build did not finish before its deadline.")

  def failure_explanation(%{build_error: "build_job_lost"}),
    do: dgettext("dashboard_account", "The build stopped unexpectedly before reporting a result.")

  def failure_explanation(_image), do: dgettext("dashboard_account", "The image could not be converted.")

  def usage_total(usage, metric), do: usage |> Enum.map(&Map.fetch!(&1, metric)) |> Enum.sum()

  def usage_trend(usage, previous_usage, metric) do
    metric = String.to_existing_atom(metric)
    current = usage_total(usage, metric)
    previous = usage_total(previous_usage, metric)

    # A percentage of nothing is undefined, so usage that grew from zero shows
    # no trend instead of "No change".
    value =
      cond do
        previous != 0 -> (current - previous) / previous * 100
        current == 0 -> 0
        true -> nil
      end

    %{value: value, value_label: nil, label: dgettext("dashboard_account", "since last period")}
  end

  def usage_series(usage, "jobs"),
    do: %{
      name: dgettext("dashboard_account", "Runner jobs"),
      color: "var:noora-chart-primary",
      data: Enum.map(usage, & &1.jobs)
    }

  def usage_series(usage, "sandboxes"),
    do: %{
      name: dgettext("dashboard_account", "Sandboxes"),
      color: "var:noora-chart-secondary",
      data: Enum.map(usage, & &1.sandboxes)
    }

  def reference_kind(:runner_profile), do: dgettext("dashboard_account", "Runner profile")
  def reference_kind(:agent_environment), do: dgettext("dashboard_account", "Agent environment")

  @doc "The image's references counted by kind, for the Details card."
  def used_by_counts([]), do: dgettext("dashboard_account", "Not used")

  def used_by_counts(refs) do
    profiles = Enum.count(refs, &(&1.kind == :runner_profile))
    environments = Enum.count(refs, &(&1.kind == :agent_environment))

    [
      profiles > 0 &&
        dngettext("dashboard_account", "%{count} runner profile", "%{count} runner profiles", profiles),
      environments > 0 &&
        dngettext("dashboard_account", "%{count} agent environment", "%{count} agent environments", environments)
    ]
    |> Enum.filter(& &1)
    |> Enum.join(", ")
  end

  # `docker.io/library/ubuntu@sha256:<64 hex>` reads as the repository and a
  # short digest; the full reference stays on the image's page.
  # An image built from a Dockerfile has no source until its first build.
  def short_source(nil), do: dgettext("dashboard_account", "Dockerfile, not built yet")

  def short_source(source) do
    case String.split(source, "@sha256:", parts: 2) do
      [repository, digest] -> "#{repository}@#{String.slice(digest, 0, 12)}"
      _ -> source
    end
  end

  def relative(iso8601) when is_binary(iso8601) do
    {:ok, datetime, _offset} = DateTime.from_iso8601(iso8601)
    relative(datetime)
  end

  def relative(datetime), do: DateFormatter.from_now(datetime)
end
