defmodule TuistWeb.ImagesLive do
  @moduledoc false
  use TuistWeb, :live_view
  use Noora

  alias Tuist.Authorization
  alias Tuist.FeatureFlags
  alias Tuist.Images
  alias Tuist.Images.Builds
  alias Tuist.Utilities.DateFormatter
  alias TuistWeb.Errors.NotFoundError

  @register_modal_id "register-image-modal"
  @update_modal_id "update-image-modal"
  @refresh_ms 5_000

  @impl true
  def mount(_params, _session, %{assigns: %{selected_account: account, current_user: user}} = socket) do
    if not enabled?(user, account), do: raise(NotFoundError)

    # The app layout renders no flashes, so one left over from another page,
    # such as the login's "Welcome back!", would otherwise surface here. This
    # page only shows the errors its own events raise.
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
       versions: []
     )
     |> reset_form()
     |> reset_update_form()}
  end

  @doc "Whether the account's Images pages are available to `user`."
  def enabled?(user, account),
    do: FeatureFlags.account_images_enabled?(account) and Authorization.authorize(:account_update, user, account) == :ok

  @impl true
  def handle_params(params, _uri, socket) do
    {:noreply, socket |> assign(:selected_id, params["id"]) |> load()}
  end

  @impl true
  def handle_info(:refresh, socket), do: {:noreply, socket |> assign(:refresh_scheduled, false) |> load()}

  @impl true
  # A form change, rather than keyup, so pasted and autofilled values arrive too.
  def handle_event("update_form", params, socket) do
    {:noreply,
     assign(socket,
       form_name: Map.get(params, "name", socket.assigns.form_name),
       form_source: Map.get(params, "source", socket.assigns.form_source),
       form_error: nil
     )}
  end

  def handle_event("update_source_form", params, socket),
    do:
      {:noreply,
       assign(socket, update_source: Map.get(params, "source", socket.assigns.update_source), update_error: nil)}

  def handle_event("update_modal_open_change", %{"open" => false}, socket), do: {:noreply, reset_update_form(socket)}
  def handle_event("update_modal_open_change", _params, socket), do: {:noreply, socket}

  def handle_event("dismiss_update", _params, socket),
    do: {:noreply, socket |> reset_update_form() |> push_event("close-modal", %{id: @update_modal_id})}

  def handle_event("update_source", params, %{assigns: %{selected: %{id: id}}} = socket) do
    socket = assign(socket, :update_source, Map.get(params, "source", socket.assigns.update_source))

    with_authorized(socket, fn account ->
      case Images.update_source(account, id, %{source: String.trim(socket.assigns.update_source)}) do
        {:ok, _image} ->
          {:noreply, socket |> reset_update_form() |> push_event("close-modal", %{id: @update_modal_id}) |> load()}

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
        form_source: Map.get(params, "source", socket.assigns.form_source)
      )

    with_authorized(socket, fn account ->
      attrs = %{name: String.trim(socket.assigns.form_name), source: String.trim(socket.assigns.form_source)}

      case Images.register(account, attrs) do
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
        case Builds.request(account, id) do
          {:ok, _image} ->
            socket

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

  def handle_event("delete", _params, %{assigns: %{selected: %{id: id}}} = socket) do
    with_authorized(socket, fn account ->
      case Images.delete(account, id) do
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

    pending = selected && Images.pending_update(selected)
    usage = if selected, do: Images.usage(selected), else: []
    versions = if selected, do: Images.serialize_versions(selected), else: []

    socket
    |> assign(
      images: images,
      references: references,
      selected: selected,
      pending: pending,
      usage: usage,
      versions: versions
    )
    |> assign(:head_title, head_title(account, selected))
    |> schedule_refresh(if(selected, do: Enum.reject([selected, pending], &is_nil/1), else: images))
  end

  # Poll while a build is pending; a build reaches converted or failed within
  # its deadline, after which the page stops polling.
  defp schedule_refresh(socket, images) do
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

  defp reset_form(socket), do: assign(socket, form_name: "", form_source: "", form_error: nil)
  defp reset_update_form(socket), do: assign(socket, update_source: "", update_error: nil)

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

  @doc "An image takes a new source once it has been built, unless it or its update is building."
  def updatable?(image, pending), do: image.state != "registered" and deletable?(image, pending)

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

  def retry_hint,
    do:
      dgettext(
        "dashboard_account",
        "Update the image to a corrected source to try again. The image keeps its name, so profiles and environments that use it don't change."
      )

  def reference_kind(:runner_profile), do: dgettext("dashboard_account", "Runner profile")
  def reference_kind(:agent_environment), do: dgettext("dashboard_account", "Agent environment")

  def used_by_label([]), do: dgettext("dashboard_account", "Unused")

  def used_by_label(refs), do: dngettext("dashboard_account", "%{count} reference", "%{count} references", length(refs))

  # `docker.io/library/ubuntu@sha256:<64 hex>` reads as the repository and a
  # short digest; the full reference stays on the image's page.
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
