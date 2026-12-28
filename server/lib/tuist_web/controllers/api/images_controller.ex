defmodule TuistWeb.API.ImagesController do
  use OpenApiSpex.ControllerSpecs
  use TuistWeb, :controller

  alias OpenApiSpex.Schema
  alias Tuist.Ecto.Utils
  alias Tuist.FeatureFlags
  alias Tuist.Images
  alias Tuist.Images.Builds
  alias TuistWeb.API.Authorization.AuthorizationPlug
  alias TuistWeb.API.Responses
  alias TuistWeb.API.Schemas.AccountImage
  alias TuistWeb.API.Schemas.AccountImageBuild
  alias TuistWeb.API.Schemas.AccountImageUsage
  alias TuistWeb.API.Schemas.AccountImageVersion
  alias TuistWeb.API.Schemas.Error
  alias TuistWeb.Authentication

  plug TuistWeb.Plugs.LoaderPlug
  plug AuthorizationPlug, {:account, :account, :images_update}
  plug :require_account_images
  plug TuistWeb.Plugs.CastAndValidate, json_render_error_v2: true, render_error: TuistWeb.RenderAPIErrorPlug
  plug :no_store

  tags ["Images"]

  @account_parameters [account_handle: [in: :path, type: :string, required: true]]
  @image_parameters @account_parameters ++ [image_id: [in: :path, type: :string, required: true]]

  operation :index,
    summary: "List account image source registrations.",
    operation_id: "listAccountImages",
    description:
      "Account administrators only, on accounts with account images enabled (early access). At most 20 registrations per account.",
    parameters: @account_parameters,
    responses: %{
      ok:
        {"Image registrations", "application/json",
         %Schema{
           type: :object,
           properties: %{images: %Schema{type: :array, items: AccountImage}},
           required: [:images]
         }},
      forbidden: {"Forbidden", "application/json", Error},
      too_many_requests: Responses.authorization_throttled()
    }

  def index(%{assigns: %{selected_account: account}} = conn, _params) do
    json(conn, %{images: Images.serialize_all(account)})
  end

  operation :create,
    summary: "Register an OCI image source by tag or digest.",
    operation_id: "registerAccountImage",
    description:
      "Account administrators only. Saves an immutable source for a future image build; does not start a build. Accepts a docker.io or ghcr.io reference by tag (docker.io/library/ubuntu:24.04, or ubuntu:24.04 for an official Docker Hub image; no tag means latest) or pinned with a lowercase SHA-256 digest. A tag is resolved once, at registration, to the digest its registry serves; the image runs that digest and keeps the tag as `source_ref`. Sources must be anonymously pullable; registration does not verify access or compatibility. Repeating the same name and source returns the same registration. A name cannot be repointed to a different source. Instead of a source, pass a `dockerfile` (up to 64 KiB) for Tuist to build: its build starts with the image's first build, runs in an isolated VM with public internet access and no build context, and pushes to Tuist's image registry, whose digest becomes the image's source.",
    parameters: @account_parameters,
    request_body:
      {"Image source", "application/json",
       %Schema{
         type: :object,
         additionalProperties: false,
         properties: %{
           name: %Schema{type: :string, maxLength: 32},
           source: %Schema{type: :string, maxLength: 512},
           dockerfile: %Schema{type: :string, maxLength: 65_536},
           target_platform: %Schema{type: :string, enum: ["linux/amd64"], default: "linux/amd64"}
         },
         required: [:name]
       }},
    responses: %{
      created: {"Image registration (also returned on replay)", "application/json", AccountImage},
      bad_request: {"Malformed fields", "application/json", Error},
      forbidden: {"Forbidden", "application/json", Error},
      unprocessable_entity: {"Invalid source, name conflict or image limit reached", "application/json", Error},
      too_many_requests: Responses.authorization_throttled()
    }

  def create(%{assigns: %{selected_account: account}, body_params: body} = conn, _params) do
    case Images.register(account, body, Authentication.authenticated_subject(conn)) do
      {:ok, image} ->
        conn |> put_status(:created) |> json(serialize(image))

      {:error, changeset} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{message: Images.registration_error_message(changeset), errors: Utils.errors_on(changeset)})
    end
  end

  operation :show,
    summary: "Get an account image source registration.",
    operation_id: "getAccountImage",
    parameters: @image_parameters,
    responses: %{
      ok: {"Image registration", "application/json", AccountImage},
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
      "Queues one isolated anonymous pull and conversion, which checks that the image meets the guest contract. Poll the image until its state is converted or failed. Replays return the same build; only one build per registration and one active build per account are allowed. A converted image can be selected by Linux sandboxes (`sandbox_template`) and Linux runner profiles (`account_image_id`). Builds must be enabled by the deployment.",
    parameters: @image_parameters,
    responses: %{
      accepted: {"Current image build", "application/json", AccountImage},
      forbidden: {"Forbidden", "application/json", Error},
      not_found: {"Image not found", "application/json", Error},
      conflict: {"An account build is already active", "application/json", Error},
      service_unavailable: {"Image builds are disabled", "application/json", Error},
      too_many_requests: Responses.authorization_throttled()
    }

  def build(%{assigns: %{selected_account: account}, params: %{image_id: id}} = conn, _params) do
    case Builds.request(account, id, Authentication.authenticated_subject(conn)) do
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

  operation :update,
    summary: "Update an account image to a new source.",
    operation_id: "updateAccountImage",
    description:
      "Account administrators only. Builds a new source for the image under the same name and ID, with the same rules as registration. Omit `source` to resolve the image's tag (`source_ref`) again and build the digest it now points to; an image registered by digest needs a source. An image built from a Dockerfile builds it again when given neither, picking up newer base images, or takes a new `dockerfile`. The image keeps running its current source while the update builds; once it converts, runner profiles run the new source on their next job and agent environments boot its sandbox template. A failed update leaves the image as it was and is reported in `pending_update`. Starting another update replaces a failed one. Poll the image until `pending_update` is gone or failed. An image that has not converted yet (`registered`, or `failed` on its first build) runs nothing, so it takes the new source or `dockerfile` in place and builds it; poll its own `state` instead.",
    parameters: @image_parameters,
    request_body:
      {"New source", "application/json",
       %Schema{
         type: :object,
         additionalProperties: false,
         properties: %{
           source: %Schema{type: :string, maxLength: 512},
           dockerfile: %Schema{type: :string, maxLength: 65_536}
         }
       }},
    responses: %{
      accepted: {"Image with its pending update", "application/json", AccountImage},
      forbidden: {"Forbidden", "application/json", Error},
      not_found: {"Image not found", "application/json", Error},
      conflict: {"An account build is already active", "application/json", Error},
      unprocessable_entity: {"Invalid source", "application/json", Error},
      service_unavailable: {"Image builds are disabled", "application/json", Error},
      too_many_requests: Responses.authorization_throttled()
    }

  def update(%{assigns: %{selected_account: account}, params: %{image_id: id}, body_params: body} = conn, _params) do
    case Images.update_source(account, id, body, Authentication.authenticated_subject(conn)) do
      {:ok, image} ->
        conn |> put_status(:accepted) |> json(serialize(image))

      {:error, %Ecto.Changeset{} = changeset} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{message: Images.registration_error_message(changeset), errors: Utils.errors_on(changeset)})

      {:error, :not_found} ->
        not_found(conn)

      {:error, :builds_disabled} ->
        conn |> put_status(:service_unavailable) |> json(%{message: "Image builds are not enabled."})

      {:error, :build_in_progress} ->
        conn |> put_status(:conflict) |> json(%{message: "An image build is already active for this account."})
    end
  end

  operation :versions,
    summary: "List an account image's versions.",
    operation_id: "listAccountImageVersions",
    description:
      "Account administrators only. The sources the image converted, newest first: its first build and each update that replaced its source. `current` marks the version the image runs now. A building or failed update is not a version yet; read it from the image's `pending_update`.",
    parameters: @image_parameters,
    responses: %{
      ok:
        {"Image versions", "application/json",
         %Schema{
           type: :object,
           properties: %{versions: %Schema{type: :array, items: AccountImageVersion}},
           required: [:versions]
         }},
      forbidden: {"Forbidden", "application/json", Error},
      not_found: {"Image not found", "application/json", Error},
      too_many_requests: Responses.authorization_throttled()
    }

  def versions(%{assigns: %{selected_account: account}, params: %{image_id: id}} = conn, _params) do
    case Images.get(account, id) do
      {:ok, image} -> json(conn, %{versions: Images.serialize_versions(image)})
      {:error, :not_found} -> not_found(conn)
    end
  end

  operation :builds,
    summary: "List an account image's builds.",
    operation_id: "listAccountImageBuilds",
    description:
      "Account administrators only. The image's latest 20 builds, its first and its updates', newest first, without their output. Read one with its `build_id` for its output; follow a running build by reading it until its state is converted or failed.",
    parameters: @image_parameters,
    responses: %{
      ok:
        {"Image builds", "application/json",
         %Schema{
           type: :object,
           properties: %{builds: %Schema{type: :array, items: AccountImageBuild}},
           required: [:builds]
         }},
      forbidden: {"Forbidden", "application/json", Error},
      not_found: {"Image not found", "application/json", Error},
      too_many_requests: Responses.authorization_throttled()
    }

  def builds(%{assigns: %{selected_account: account}, params: %{image_id: id}} = conn, _params) do
    case Images.get(account, id) do
      {:ok, image} -> json(conn, %{builds: Enum.map(Builds.list(image), &Builds.serialize/1)})
      {:error, :not_found} -> not_found(conn)
    end
  end

  operation :show_build,
    summary: "Show one of an account image's builds, with its output.",
    operation_id: "getAccountImageBuild",
    description:
      "Account administrators only. A build from `listAccountImageBuilds`, with the last 256 KiB of its Dockerfile build's output in `log`: read live while the Dockerfile builds, and kept once it ends. `log` is null for images from a public source, which Tuist only converts.",
    parameters: @image_parameters ++ [build_id: [in: :path, type: :string, required: true]],
    responses: %{
      ok: {"Image build", "application/json", AccountImageBuild},
      forbidden: {"Forbidden", "application/json", Error},
      not_found: {"Image or build not found", "application/json", Error},
      too_many_requests: Responses.authorization_throttled()
    }

  def show_build(%{assigns: %{selected_account: account}, params: %{image_id: id, build_id: build_id}} = conn, _params) do
    with {:ok, image} <- Images.get(account, id),
         {:ok, build} <- Builds.get(image, build_id) do
      json(conn, Builds.serialize(build, log: true))
    else
      {:error, :not_found} -> not_found(conn)
    end
  end

  operation :usage,
    summary: "Show an account image's usage.",
    operation_id: "getAccountImageUsage",
    description:
      "Account administrators only. Runner jobs and sandboxes started from any of the image's versions on each of the last `days` days (UTC), oldest first, their totals, and when the image was last used at any time.",
    parameters:
      @image_parameters ++
        [
          days: [
            in: :query,
            type: %Schema{type: :integer, minimum: 1, maximum: Images.usage_max_days(), default: 14},
            description: "Days to report, including today."
          ]
        ],
    responses: %{
      ok: {"Image usage", "application/json", AccountImageUsage},
      bad_request: {"Invalid days", "application/json", Error},
      forbidden: {"Forbidden", "application/json", Error},
      not_found: {"Image not found", "application/json", Error},
      too_many_requests: Responses.authorization_throttled()
    }

  def usage(%{assigns: %{selected_account: account}, params: %{image_id: id} = params} = conn, _params) do
    case Images.get(account, id) do
      {:ok, image} -> json(conn, Images.usage_summary(image, Map.get(params, :days, 14)))
      {:error, :not_found} -> not_found(conn)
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
    case Images.delete(account, id, Authentication.authenticated_subject(conn)) do
      :ok ->
        send_resp(conn, :no_content, "")

      {:error, :not_found} ->
        not_found(conn)

      {:error, :build_in_progress} ->
        conn |> put_status(:conflict) |> json(%{message: "Wait for the image build to finish before deleting it."})

      {:error, :in_use} ->
        message = account |> Images.get(id) |> in_use_message()
        conn |> put_status(:conflict) |> json(%{message: message})
    end
  end

  defp serialize(image), do: Images.serialize(image)

  defp in_use_message({:ok, image}), do: image |> Images.references_of() |> Images.in_use_message()

  defp require_account_images(%{assigns: %{selected_account: account}} = conn, _opts) do
    if FeatureFlags.account_images_enabled?(account) do
      conn
    else
      conn
      |> put_status(:forbidden)
      |> json(%{message: "Account images are in early access and not enabled for this account."})
      |> halt()
    end
  end

  defp no_store(conn, _opts), do: put_resp_header(conn, "cache-control", "private, no-store")
  defp not_found(conn), do: conn |> put_status(:not_found) |> json(%{message: "Image not found."})
end
