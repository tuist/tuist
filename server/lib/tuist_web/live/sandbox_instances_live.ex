defmodule TuistWeb.SandboxInstancesLive do
  @moduledoc false
  use TuistWeb, :live_view
  use Noora

  import Noora.Filter
  import TuistWeb.SandboxesLive, only: [flash_alerts: 1, sandboxes_table: 1]

  alias Noora.Filter
  alias Tuist.Authorization
  alias Tuist.Environment
  alias Tuist.FeatureFlags
  alias Tuist.Runners.Catalog
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Query, as: SandboxQuery
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.Xcode
  alias TuistWeb.SandboxesLive
  alias TuistWeb.Utilities.Query

  @refresh_interval 5_000
  @page_size 20
  @sorts ["created", "last_active", "name"]
  @statuses ~w(active idle starting resuming paused archived failed)a
  @create_modal_id "sandbox-create-modal"
  # The Linux shapes the API documents. `Sandbox.shapes/1` also holds the
  # internal ones integrations boot.
  @linux_shapes [{2, 4096}, {4, 8192}, {8, 16_384}]

  @impl true
  def mount(_params, _session, %{assigns: %{selected_account: account, current_user: user}} = socket) do
    SandboxesLive.ensure_available!(user, account)

    if connected?(socket), do: Process.send_after(self(), :refresh, @refresh_interval)

    {:ok,
     socket
     |> assign(
       head_title: "#{dgettext("dashboard_sandboxes", "Instances")} · #{account.name} · Tuist",
       available_filters: available_filters(account),
       create_modal_id: @create_modal_id,
       can_create: Authorization.authorize(:sandboxes_write, user, account) == :ok,
       create_platforms: Enum.filter([:linux, :darwin], &FeatureFlags.sandbox_platform_enabled?(account, &1)),
       xcode_versions: Xcode.versions(),
       macos_releases: Xcode.os_versions(),
       persistent_available: not is_nil(Environment.sandbox_archive_after_hours()),
       creating: false
     )
     |> reset_create_form()}
  end

  @impl true
  def handle_params(params, uri, socket) do
    sort_by = if params["sort_by"] in @sorts, do: params["sort_by"], else: "created"

    {:noreply,
     socket
     |> assign(
       uri: URI.parse(uri),
       search: String.slice(params["search"] || "", 0, 200),
       active_filters: Filter.Operations.decode_filters_from_query(params, socket.assigns.available_filters),
       sort_by: sort_by,
       sort_order: if(params["sort_order"] in ["asc", "desc"], do: params["sort_order"], else: default_order(sort_by)),
       page: parse_page(params["page"])
     )
     |> load()}
  end

  @impl true
  def handle_event("search", %{"search" => search}, socket) do
    {:noreply,
     push_patch(socket,
       to: list_path(socket, socket.assigns.uri.query |> Query.put("search", search) |> Query.drop("page"))
     )}
  end

  def handle_event("add_filter", %{"value" => filter_id}, socket) do
    params = Filter.Operations.add_filter_to_query(filter_id, socket, decoded_query(socket))

    {:noreply,
     socket
     |> push_patch(to: list_path(socket, params |> Map.delete("page") |> URI.encode_query()))
     |> push_event("open-dropdown", %{id: "filter-#{filter_id}-value-dropdown"})
     |> push_event("open-popover", %{id: "filter-#{filter_id}-value-popover"})}
  end

  def handle_event("update_filter", params, socket) do
    params = Filter.Operations.update_filters_in_query(params, socket, decoded_query(socket))

    {:noreply,
     socket
     |> push_patch(to: list_path(socket, params |> Map.delete("page") |> URI.encode_query()))
     |> push_event("close-dropdown", %{id: "all", all: true})
     |> push_event("close-popover", %{id: "all", all: true})}
  end

  def handle_event("open_create_modal", _params, socket), do: {:noreply, reset_create_form(socket)}

  def handle_event("close_create_modal", _params, socket),
    do: {:noreply, socket |> reset_create_form() |> push_event("close-modal", %{id: @create_modal_id})}

  # Noora's modal hook reports escape and click-outside closes too.
  def handle_event("create_modal_open_changed", %{"open" => false}, socket), do: {:noreply, reset_create_form(socket)}
  def handle_event("create_modal_open_changed", _params, socket), do: {:noreply, socket}

  def handle_event("update_create_form", params, socket),
    do: {:noreply, assign(socket, create_name: params["name"] || "", create_error: nil)}

  def handle_event("select_create_platform", %{"value" => [value]}, socket) do
    case Enum.find(socket.assigns.create_platforms, &(Atom.to_string(&1) == value)) do
      nil -> {:noreply, socket}
      platform -> {:noreply, set_create_platform(socket, platform)}
    end
  end

  def handle_event("select_create_shape", %{"value" => [value]}, socket) do
    case Enum.find(create_shapes(socket.assigns.create_platform), &(shape_value(&1) == value)) do
      nil -> {:noreply, socket}
      shape -> {:noreply, assign(socket, create_shape: shape, create_error: nil)}
    end
  end

  def handle_event("select_create_os_version", %{"value" => [value]}, socket) do
    case Enum.find(socket.assigns.macos_releases, &(&1.os_version == value)) do
      nil -> {:noreply, socket}
      release -> {:noreply, set_create_os_version(socket, release)}
    end
  end

  def handle_event("select_create_xcode", %{"value" => [value]}, socket) do
    %{macos_releases: releases, create_os_version: os_version, xcode_versions: versions} = socket.assigns

    if value in create_xcode_versions(releases, os_version, versions),
      do: {:noreply, assign(socket, create_xcode_version: value, create_error: nil)},
      else: {:noreply, socket}
  end

  def handle_event("toggle_create_persistent", _params, socket),
    do: {:noreply, update(socket, :create_persistent, &(not &1))}

  def handle_event("select_" <> _field, _params, socket), do: {:noreply, socket}

  def handle_event("create_sandbox", params, %{assigns: %{creating: false}} = socket) do
    %{selected_account: account, current_user: user} = socket.assigns
    socket = assign(socket, create_name: params["name"] || socket.assigns.create_name)

    # An open page can outlive the member's role or the account's flag.
    if FeatureFlags.sandboxes_enabled?(account) and Authorization.authorize(:sandboxes_write, user, account) == :ok do
      create_params = create_params(socket.assigns)

      {:noreply,
       socket
       |> assign(creating: true, create_error: nil)
       |> start_async(:create, fn ->
         # Its own task, since leaving the page kills this one, which left a
         # create waiting for a host `creating` for good (production, 2026-12-26).
         Tuist.Sandboxes.Tasks
         |> Task.Supervisor.async_nolink(fn -> SandboxQuery.run(:create, account, create_params, user) end)
         |> Task.await(:infinity)
       end)}
    else
      {:noreply, assign(socket, create_error: create_error_message(:forbidden))}
    end
  end

  def handle_event("create_sandbox", _params, socket), do: {:noreply, socket}

  # A full redirect rather than a live navigation: live navigation removes the
  # modal's portaled content as soon as it starts, leaving an empty dialog on
  # screen until the sandbox page joins. A redirect keeps the dialog, spinner
  # included, until the browser paints the new page.
  @impl true
  def handle_async(:create, {:ok, {:ok, %{id: id}}}, socket) do
    {:noreply, redirect(socket, to: ~p"/#{socket.assigns.selected_account.name}/sandboxes/#{id}")}
  end

  def handle_async(:create, {:ok, {:error, reason}}, socket),
    do: {:noreply, assign(socket, creating: false, create_error: create_error_message(reason))}

  def handle_async(:create, {:exit, _reason}, socket),
    do: {:noreply, assign(socket, creating: false, create_error: create_error_message(nil))}

  @impl true
  def handle_info(:refresh, socket) do
    Process.send_after(self(), :refresh, @refresh_interval)
    {:noreply, load(socket)}
  end

  defp reset_create_form(socket) do
    socket
    |> assign(create_name: "", create_error: nil, create_xcode_version: List.first(socket.assigns.xcode_versions))
    |> set_create_os_version(List.first(socket.assigns.macos_releases))
    |> set_create_platform(List.first(socket.assigns.create_platforms, :linux))
  end

  # Each macOS release serves its own Xcodes, so picking one starts from its first.
  defp set_create_os_version(socket, nil), do: assign(socket, create_os_version: nil)

  defp set_create_os_version(socket, %{os_version: os_version, xcode_versions: [xcode | _]}),
    do: assign(socket, create_os_version: os_version, create_xcode_version: xcode, create_error: nil)

  @doc "The Xcodes the chosen macOS release serves, or every served one when the server names no release."
  def create_xcode_versions(releases, os_version, versions) do
    case Enum.find(releases, &(&1.os_version == os_version)) do
      nil -> versions
      release -> release.xcode_versions
    end
  end

  @doc "A macOS release as Runners → Profiles names it, such as `Tahoe (macOS 26.6.2)`."
  def os_version_label(os_version) do
    case Catalog.find_macos_os_version(os_version) do
      nil -> os_version
      entry -> "#{entry.label} (#{entry.version_label})"
    end
  end

  defp set_create_platform(socket, platform) do
    assign(socket,
      create_platform: platform,
      create_shape: platform |> create_shapes() |> List.first(),
      create_persistent: false,
      create_error: nil
    )
  end

  def create_shapes(:darwin), do: Sandbox.shapes(:darwin)
  def create_shapes(_platform), do: @linux_shapes

  def shape_value({vcpus, memory_mb}), do: "#{vcpus}-#{memory_mb}"

  # A Linux sandbox boots with `Sandbox.burst_vcpus/0` whatever its shape,
  # which picks its memory and the vCPUs it is guaranteed.
  def shape_label(:darwin, {vcpus, memory_mb}),
    do: dgettext("dashboard_sandboxes", "%{vcpus} vCPUs · %{memory} GB", vcpus: vcpus, memory: div(memory_mb, 1024))

  def shape_label(_platform, {_vcpus, memory_mb}),
    do:
      dngettext(
        "dashboard_sandboxes",
        "%{memory} GB · %{count} guaranteed vCPU",
        "%{memory} GB · %{count} guaranteed vCPUs",
        Sandbox.vcpus(Sandbox.guaranteed_cpu_milli(%{platform: :linux, memory_mb: memory_mb})),
        memory: div(memory_mb, 1024)
      )

  def platform_label(:darwin), do: "macOS"
  def platform_label(_platform), do: "Linux"

  # The same request body `POST /sandboxes` takes, so the dashboard creates
  # what the API would: the platform's defaults fill the rest.
  defp create_params(assigns) do
    {vcpus, memory_mb} = assigns.create_shape
    name = String.trim(assigns.create_name)

    params = %{"platform" => Atom.to_string(assigns.create_platform), "vcpus" => vcpus, "memory_mb" => memory_mb}
    params = if name == "", do: params, else: Map.put(params, "name", name)

    case assigns.create_platform do
      # The default Xcode on the default release is the `macos` template,
      # which has warm VMs, and only a create naming neither boots it.
      # `macos` ignores `os_version`, so any other release names its Xcode.
      :darwin ->
        default_release? = assigns.create_os_version == get_in(assigns.macos_releases, [Access.at(0), :os_version])

        if default_release? and assigns.create_xcode_version == List.first(assigns.xcode_versions),
          do: params,
          else:
            params
            |> Map.put("xcode_version", assigns.create_xcode_version)
            |> then(&if(default_release?, do: &1, else: Map.put(&1, "os_version", assigns.create_os_version)))

      _linux ->
        if assigns.persistent_available and assigns.create_persistent,
          do: Map.put(params, "persistent", true),
          else: params
    end
  end

  defp create_error_message({:name_taken, name, _id}),
    do: dgettext("dashboard_sandboxes", "Another sandbox is already named %{name}.", name: name)

  defp create_error_message(%Ecto.Changeset{} = changeset), do: SandboxQuery.error(changeset).message

  defp create_error_message(:no_capacity),
    do:
      dgettext(
        "dashboard_sandboxes",
        "Every sandbox host is busy right now. Macs are shared with CI jobs, which usually free up within minutes."
      )

  defp create_error_message(:sandbox_concurrency_limit),
    do: dgettext("dashboard_sandboxes", "The account is using all of its Linux sandbox CPU or memory.")

  defp create_error_message(:sandbox_macos_concurrency_limit),
    do: dgettext("dashboard_sandboxes", "The account is running all the Macs its macOS sandbox limit allows.")

  defp create_error_message(:sandbox_member_concurrency_limit),
    do: dgettext("dashboard_sandboxes", "You are running as many sandboxes as each member may.")

  defp create_error_message({:platform_not_enabled, :darwin}),
    do: dgettext("dashboard_sandboxes", "macOS sandboxes are not enabled for this account yet.")

  defp create_error_message({:platform_not_enabled, _platform}),
    do: dgettext("dashboard_sandboxes", "Linux sandboxes are not enabled for this account yet.")

  defp create_error_message(:allowance_exhausted),
    do:
      dgettext(
        "dashboard_sandboxes",
        "The account has used this month's free runner minutes, which sandboxes share. Upgrade the plan to keep creating sandboxes."
      )

  defp create_error_message({:rate_limited, seconds}),
    do:
      dgettext("dashboard_sandboxes", "Too many sandboxes were created in the last minute. Retry in %{seconds} seconds.",
        seconds: seconds
      )

  defp create_error_message(:forbidden),
    do: dgettext("dashboard_sandboxes", "You don't have permission to create sandboxes in this account.")

  defp create_error_message(_reason),
    do: dgettext("dashboard_sandboxes", "The sandbox could not be created. Please retry.")

  # `Filter.Operations` decodes `uri.query` itself, which raises on a URL
  # without one.
  defp decoded_query(%{assigns: %{uri: %URI{query: nil}}}), do: %{}
  defp decoded_query(%{assigns: %{uri: %URI{query: query}}}), do: URI.decode_query(query)

  defp list_path(socket, ""), do: "/#{socket.assigns.selected_account.name}/sandboxes/instances"
  defp list_path(socket, query), do: "/#{socket.assigns.selected_account.name}/sandboxes/instances?#{query}"

  defp load(%{assigns: %{selected_account: account, page: page}} = socket) do
    opts =
      [
        search: socket.assigns.search,
        sort_by: String.to_existing_atom(socket.assigns.sort_by),
        sort_order: String.to_existing_atom(socket.assigns.sort_order)
      ] ++ filter_opts(socket.assigns.active_filters)

    # One extra row tells whether a next page exists without counting every match.
    sandboxes = Sandboxes.list_sandboxes(account, opts ++ [limit: @page_size + 1, offset: (page - 1) * @page_size])

    assign(socket,
      sandboxes: Enum.take(sandboxes, @page_size),
      has_next_page?: length(sandboxes) > @page_size
    )
  end

  defp filter_opts(filters) do
    for %{id: id, operator: operator, value: value} <- filters,
        operator in [:==, :!=],
        not is_nil(value),
        opt = filter_opt(id, operator, value),
        do: opt
  end

  defp filter_opt("status", operator, status) when status in @statuses, do: {:status, {operator, status}}
  defp filter_opt("vcpus", operator, vcpus) when is_integer(vcpus), do: {:vcpus, {operator, vcpus}}
  defp filter_opt(_id, _operator, _value), do: nil

  defp available_filters(account) do
    vcpus = Sandboxes.sandbox_vcpus(account)

    [
      %Filter.Filter{
        id: "status",
        field: :status,
        display_name: dgettext("dashboard_sandboxes", "Status"),
        searchable: false,
        type: :option,
        options: @statuses,
        options_display_names: %{
          active: dgettext("dashboard_sandboxes", "Active"),
          idle: dgettext("dashboard_sandboxes", "Idle"),
          starting: dgettext("dashboard_sandboxes", "Starting"),
          resuming: dgettext("dashboard_sandboxes", "Resuming"),
          paused: dgettext("dashboard_sandboxes", "Paused"),
          archived: dgettext("dashboard_sandboxes", "Archived"),
          failed: dgettext("dashboard_sandboxes", "Failed")
        },
        operator: :==,
        value: nil
      },
      %Filter.Filter{
        id: "vcpus",
        field: :vcpus,
        display_name: dgettext("dashboard_sandboxes", "vCPUs"),
        type: :option,
        options: vcpus,
        options_display_names: Map.new(vcpus, &{&1, Integer.to_string(&1)}),
        operator: :==,
        value: nil
      }
    ]
  end

  defp parse_page(value) when is_binary(value) do
    case Integer.parse(value) do
      {page, ""} when page > 0 -> page
      _ -> 1
    end
  end

  defp parse_page(_), do: 1

  defp default_order("name"), do: "asc"
  defp default_order(_sort_by), do: "desc"

  def sort_options do
    [
      {"created", dgettext("dashboard_sandboxes", "Created")},
      {"last_active", dgettext("dashboard_sandboxes", "Last active")},
      {"name", dgettext("dashboard_sandboxes", "Instance")}
    ]
  end

  def sort_label(sort_by), do: sort_options() |> List.keyfind(sort_by, 0) |> elem(1)

  @doc """
  The patch for sorting by `column`: choosing the current one flips its
  order, another starts in its default order. Either goes back to the first
  page.
  """
  def sort_patch(assigns, column) do
    order =
      if assigns.sort_by == column,
        do: if(assigns.sort_order == "asc", do: "desc", else: "asc"),
        else: default_order(column)

    "?" <>
      (assigns.uri.query
       |> Query.put("sort_by", column)
       |> Query.put("sort_order", order)
       |> Query.drop("page"))
  end

  def page_patch(uri, page), do: "?" <> Query.put(uri.query, "page", Integer.to_string(page))
end
