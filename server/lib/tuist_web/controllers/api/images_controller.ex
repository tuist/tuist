defmodule TuistWeb.API.ImagesController do
  use OpenApiSpex.ControllerSpecs
  use TuistWeb, :controller

  alias OpenApiSpex.Schema
  alias Tuist.Ecto.Utils
  alias Tuist.Images
  alias Tuist.Images.Builds
  alias TuistWeb.API.Authorization.AuthorizationPlug
  alias TuistWeb.API.Responses
  alias TuistWeb.API.Schemas.Error

  plug TuistWeb.Plugs.LoaderPlug
  plug AuthorizationPlug, {:account, :account, :update}
  plug TuistWeb.Plugs.CastAndValidate, json_render_error_v2: true, render_error: TuistWeb.RenderAPIErrorPlug
  plug :no_store

  tags ["Images"]

  @account_parameters [account_handle: [in: :path, type: :string, required: true]]
  @image_parameters @account_parameters ++ [image_id: [in: :path, type: :string, required: true]]
  @image_schema %Schema{
    title: "AccountImage",
    type: :object,
    properties: %{
      id: %Schema{type: :string, format: :uuid},
      name: %Schema{type: :string},
      source: %Schema{type: :string},
      target_platform: %Schema{type: :string, description: "Requested build platform, currently linux/amd64."},
      state: %Schema{
        type: :string,
        description:
          "registered, queued, building, converted, failed or expired. Converted means a temporary disk artifact that a Linux sandbox can boot through `sandbox_template`; runners cannot select images yet."
      },
      sandbox_template: %Schema{
        type: :string,
        nullable: true,
        description: "Template to create a Linux sandbox from this image, set while the image is converted."
      },
      build_id: %Schema{type: :string, format: :uuid, nullable: true},
      build_error: %Schema{type: :string, nullable: true},
      inserted_at: %Schema{type: :string, format: :"date-time"},
      updated_at: %Schema{type: :string, format: :"date-time"}
    },
    required: [:id, :name, :source, :target_platform, :state, :inserted_at, :updated_at]
  }

  operation :index,
    summary: "List account image source registrations.",
    operation_id: "listAccountImages",
    description: "Account administrators only. At most 20 registrations per account.",
    parameters: @account_parameters,
    responses: %{
      ok:
        {"Image registrations", "application/json",
         %Schema{
           type: :object,
           properties: %{images: %Schema{type: :array, items: @image_schema}},
           required: [:images]
         }},
      forbidden: {"Forbidden", "application/json", Error},
      too_many_requests: Responses.authorization_throttled()
    }

  def index(%{assigns: %{selected_account: account}} = conn, _params) do
    json(conn, %{images: Enum.map(Images.list(account), &serialize/1)})
  end

  operation :create,
    summary: "Register a digest-pinned OCI image source.",
    operation_id: "registerAccountImage",
    description:
      "Account administrators only. Saves an immutable source for a future image build; does not start a build. Only fully qualified docker.io and ghcr.io references with a lowercase SHA-256 digest are accepted. Use docker.io/library/ubuntu@sha256:… for an official Docker Hub image. Sources must be anonymously pullable; registration does not verify access or compatibility. Repeating the same name and source returns the same registration. A name cannot be repointed to a different source.",
    parameters: @account_parameters,
    request_body:
      {"Image source", "application/json",
       %Schema{
         type: :object,
         additionalProperties: false,
         properties: %{
           name: %Schema{type: :string, maxLength: 32},
           source: %Schema{type: :string, maxLength: 512},
           target_platform: %Schema{type: :string, enum: ["linux/amd64"], default: "linux/amd64"}
         },
         required: [:name, :source]
       }},
    responses: %{
      created: {"Image registration (also returned on replay)", "application/json", @image_schema},
      bad_request: {"Malformed fields", "application/json", Error},
      forbidden: {"Forbidden", "application/json", Error},
      unprocessable_entity: {"Invalid source, name conflict or image limit reached", "application/json", Error},
      too_many_requests: Responses.authorization_throttled()
    }

  def create(%{assigns: %{selected_account: account}, body_params: body} = conn, _params) do
    case Images.register(account, body) do
      {:ok, image} ->
        conn |> put_status(:created) |> json(serialize(image))

      {:error, changeset} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{message: "The image registration is invalid.", errors: Utils.errors_on(changeset)})
    end
  end

  operation :show,
    summary: "Get an account image source registration.",
    operation_id: "getAccountImage",
    parameters: @image_parameters,
    responses: %{
      ok: {"Image registration", "application/json", @image_schema},
      forbidden: {"Forbidden", "application/json", Error},
      not_found: {"Image not found", "application/json", Error},
      too_many_requests: Responses.authorization_throttled()
    }

  def show(%{assigns: %{selected_account: account}, params: %{image_id: id}} = conn, _params) do
    case Images.get(account, id) do
      {:ok, image} -> json(conn, serialize(image))
      {:error, :not_found} -> not_found(conn)
    end
  end

  operation :build,
    summary: "Convert an account image source.",
    operation_id: "buildAccountImage",
    description:
      "Queues one isolated anonymous pull and conversion. Replays return the same build; only one build per registration and one active build per account are allowed. Converted artifacts expire after seven days and cannot yet be selected by a runtime. Builds must be enabled by the deployment.",
    parameters: @image_parameters,
    responses: %{
      accepted: {"Current image build", "application/json", @image_schema},
      forbidden: {"Forbidden", "application/json", Error},
      not_found: {"Image not found", "application/json", Error},
      conflict: {"An account build is already active", "application/json", Error},
      service_unavailable: {"Image builds are disabled", "application/json", Error},
      too_many_requests: Responses.authorization_throttled()
    }

  def build(%{assigns: %{selected_account: account}, params: %{image_id: id}} = conn, _params) do
    case Builds.request(account, id) do
      {:ok, image} ->
        conn |> put_status(:accepted) |> json(serialize(image))

      {:error, :not_found} ->
        not_found(conn)

      {:error, :builds_disabled} ->
        conn |> put_status(:service_unavailable) |> json(%{message: "Image builds are not enabled."})

      {:error, :build_in_progress} ->
        conn |> put_status(:conflict) |> json(%{message: "An image build is already active for this account."})
    end
  end

  operation :delete,
    summary: "Delete an account image source registration.",
    operation_id: "deleteAccountImage",
    parameters: @image_parameters,
    responses: %{
      no_content: "Image registration deleted",
      forbidden: {"Forbidden", "application/json", Error},
      not_found: {"Image not found", "application/json", Error},
      conflict: {"Build is still active, or a runner profile uses the image", "application/json", Error},
      too_many_requests: Responses.authorization_throttled()
    }

  def delete(%{assigns: %{selected_account: account}, params: %{image_id: id}} = conn, _params) do
    case Images.delete(account, id) do
      :ok ->
        send_resp(conn, :no_content, "")

      {:error, :not_found} ->
        not_found(conn)

      {:error, :build_in_progress} ->
        conn |> put_status(:conflict) |> json(%{message: "Wait for the image build to finish before deleting it."})

      {:error, :in_use} ->
        conn |> put_status(:conflict) |> json(%{message: "A runner profile uses this image. Change the profile first."})
    end
  end

  defp serialize(image) do
    image
    |> Map.take([:id, :name, :source, :target_platform, :state, :build_id, :build_error, :inserted_at, :updated_at])
    |> Map.put(:sandbox_template, Images.sandbox_template(image))
  end

  defp no_store(conn, _opts), do: put_resp_header(conn, "cache-control", "private, no-store")
  defp not_found(conn), do: conn |> put_status(:not_found) |> json(%{message: "Image not found."})
end
