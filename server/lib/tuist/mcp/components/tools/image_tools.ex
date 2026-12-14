defmodule Tuist.MCP.Components.Tools.ImageTools do
  @moduledoc false

  alias Tuist.FeatureFlags
  alias Tuist.Images
  alias Tuist.MCP.Tool, as: MCPTool

  # Same boundary as the REST API: account administration plus the
  # early-access flag.
  def authorize_account(arguments, assigns) do
    with {:ok, account} <- MCPTool.resolve_and_authorize_account(arguments, assigns, :update, :account) do
      if FeatureFlags.account_images_enabled?(account),
        do: {:ok, account},
        else: {:error, "Account images are in early access and not enabled for this account."}
    end
  end

  def image_schema do
    nullable_string = %{"type" => ["string", "null"]}

    %{
      "type" => "object",
      "properties" => %{
        "id" => %{"type" => "string"},
        "name" => %{"type" => "string"},
        "source" => %{"type" => "string", "description" => "The digest-pinned OCI image reference."},
        "target_platform" => %{"type" => "string"},
        "state" => %{
          "type" => "string",
          "enum" => ["registered", "queued", "building", "converted", "failed", "expired"],
          "description" =>
            "converted: Linux sandboxes can start from sandbox_template and Linux runner profiles can run it. expired: the sandbox artifact was removed after seven days; runner profiles can still run it."
        },
        "sandbox_template" => Map.put(nullable_string, "description", "Template for a Linux sandbox, while converted."),
        "build_id" => nullable_string,
        "build_error" => Map.put(nullable_string, "description", "Why the last build failed, as a code."),
        "build_message" => Map.put(nullable_string, "description", "The builder's explanation of a failed build."),
        "inserted_at" => %{"type" => "string"},
        "updated_at" => %{"type" => "string"}
      },
      "required" => [
        "id",
        "name",
        "source",
        "target_platform",
        "state",
        "sandbox_template",
        "build_id",
        "build_error",
        "build_message",
        "inserted_at",
        "updated_at"
      ],
      "additionalProperties" => false
    }
  end

  def account_handle_property, do: %{"type" => "string", "description" => "The account or organization handle."}
  def image_id_property, do: %{"type" => "string", "description" => "The image ID, from list_account_images."}

  def fetch(account, id) do
    case Images.get(account, id) do
      {:ok, image} -> {:ok, image}
      {:error, :not_found} -> {:error, "Image not found."}
    end
  end
end

defmodule Tuist.MCP.Components.Tools.ListAccountImages do
  @moduledoc """
  List an account's images.
  """

  use Tuist.MCP.Tool,
    name: "list_account_images",
    title: "List Account Images",
    read_only_hint: true,
    schema: %{
      "type" => "object",
      "properties" => %{"account_handle" => Tuist.MCP.Components.Tools.ImageTools.account_handle_property()},
      "required" => ["account_handle"],
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "images" => %{"type" => "array", "items" => Tuist.MCP.Components.Tools.ImageTools.image_schema()}
      },
      "required" => ["images"],
      "additionalProperties" => false
    }

  alias Tuist.Images
  alias Tuist.MCP.Components.Tools.ImageTools
  alias Tuist.MCP.Tool, as: MCPTool

  @impl EMCP.Tool
  def description,
    do:
      "List an account's images: digest-pinned OCI images that, once converted, run as Linux runner profiles' job image and as Linux sandbox templates. Requires account administrator permission; early access."

  @impl EMCP.Tool
  def call(conn, arguments) do
    with :ok <- MCPTool.validate_input(__MODULE__, arguments),
         {:ok, account} <- ImageTools.authorize_account(arguments, conn.assigns) do
      MCPTool.json_response(%{images: account |> Images.list() |> Enum.map(&Images.serialize/1)}, __MODULE__)
    else
      {:error, message} -> EMCP.Tool.error(message)
    end
  end
end

defmodule Tuist.MCP.Components.Tools.GetAccountImage do
  @moduledoc """
  Get an account image, for example to follow its build.
  """

  use Tuist.MCP.Tool,
    name: "get_account_image",
    title: "Get Account Image",
    read_only_hint: true,
    schema: %{
      "type" => "object",
      "properties" => %{
        "account_handle" => Tuist.MCP.Components.Tools.ImageTools.account_handle_property(),
        "image_id" => Tuist.MCP.Components.Tools.ImageTools.image_id_property()
      },
      "required" => ["account_handle", "image_id"],
      "additionalProperties" => false
    },
    output_schema: Tuist.MCP.Components.Tools.ImageTools.image_schema()

  alias Tuist.Images
  alias Tuist.MCP.Components.Tools.ImageTools
  alias Tuist.MCP.Tool, as: MCPTool

  @impl EMCP.Tool
  def description,
    do:
      "Get an account image and its build state. Poll it after build_account_image until the state is converted or failed. Requires account administrator permission; early access."

  @impl EMCP.Tool
  def call(conn, arguments) do
    with :ok <- MCPTool.validate_input(__MODULE__, arguments),
         {:ok, account} <- ImageTools.authorize_account(arguments, conn.assigns),
         {:ok, image} <- ImageTools.fetch(account, arguments["image_id"]) do
      MCPTool.json_response(Images.serialize(image), __MODULE__)
    else
      {:error, message} -> EMCP.Tool.error(message)
    end
  end
end

defmodule Tuist.MCP.Components.Tools.RegisterAccountImage do
  @moduledoc """
  Register a digest-pinned OCI image as an account image.
  """

  use Tuist.MCP.Tool,
    name: "register_account_image",
    title: "Register Account Image",
    read_only_hint: false,
    destructive_hint: false,
    schema: %{
      "type" => "object",
      "properties" => %{
        "account_handle" => Tuist.MCP.Components.Tools.ImageTools.account_handle_property(),
        "name" => %{
          "type" => "string",
          "description" => "A name for the image, unique in the account, up to 32 characters."
        },
        "source" => %{
          "type" => "string",
          "description" =>
            "A fully qualified docker.io or ghcr.io reference with a lowercase SHA-256 digest, for example docker.io/library/ubuntu@sha256:…. It must be anonymously pullable and linux/amd64."
        }
      },
      "required" => ["account_handle", "name", "source"],
      "additionalProperties" => false
    },
    output_schema: Tuist.MCP.Components.Tools.ImageTools.image_schema()

  alias Tuist.Images
  alias Tuist.MCP.Components.Tools.ImageTools
  alias Tuist.MCP.Tool, as: MCPTool

  @impl EMCP.Tool
  def description,
    do:
      "Register a digest-pinned OCI image on an account. Registration doesn't pull or check it; call build_account_image next. Repeating the same name and source returns the same image, and a name can't point to another source. At most 20 images per account. Requires account administrator permission; early access."

  @impl EMCP.Tool
  def call(conn, arguments) do
    with :ok <- MCPTool.validate_input(__MODULE__, arguments),
         {:ok, account} <- ImageTools.authorize_account(arguments, conn.assigns) do
      case Images.register(account, Map.take(arguments, ["name", "source"])) do
        {:ok, image} -> MCPTool.json_response(Images.serialize(image), __MODULE__)
        {:error, changeset} -> EMCP.Tool.error(Images.registration_error_message(changeset))
      end
    else
      {:error, message} -> EMCP.Tool.error(message)
    end
  end
end

defmodule Tuist.MCP.Components.Tools.BuildAccountImage do
  @moduledoc """
  Convert a registered account image.
  """

  use Tuist.MCP.Tool,
    name: "build_account_image",
    title: "Build Account Image",
    read_only_hint: false,
    destructive_hint: false,
    schema: %{
      "type" => "object",
      "properties" => %{
        "account_handle" => Tuist.MCP.Components.Tools.ImageTools.account_handle_property(),
        "image_id" => Tuist.MCP.Components.Tools.ImageTools.image_id_property()
      },
      "required" => ["account_handle", "image_id"],
      "additionalProperties" => false
    },
    output_schema: Tuist.MCP.Components.Tools.ImageTools.image_schema()

  alias Tuist.Images
  alias Tuist.Images.Builds
  alias Tuist.MCP.Components.Tools.ImageTools
  alias Tuist.MCP.Tool, as: MCPTool

  @impl EMCP.Tool
  def description,
    do:
      "Pull and convert a registered account image in an isolated build that runs none of the image's code, and check it meets the guest contract. Builds usually take a few minutes; poll get_account_image until it is converted or failed. One build per image and one active build per account. Requires account administrator permission; early access."

  @impl EMCP.Tool
  def call(conn, arguments) do
    with :ok <- MCPTool.validate_input(__MODULE__, arguments),
         {:ok, account} <- ImageTools.authorize_account(arguments, conn.assigns),
         {:ok, image} <- build(account, arguments["image_id"]) do
      MCPTool.json_response(Images.serialize(image), __MODULE__)
    else
      {:error, message} -> EMCP.Tool.error(message)
    end
  end

  defp build(account, id) do
    case Builds.request(account, id) do
      {:ok, image} -> {:ok, image}
      {:error, :not_found} -> {:error, "Image not found."}
      {:error, :builds_disabled} -> {:error, "Image builds are not enabled."}
      {:error, :build_in_progress} -> {:error, "An image build is already active for this account."}
    end
  end
end

defmodule Tuist.MCP.Components.Tools.DeleteAccountImage do
  @moduledoc """
  Delete an account image.
  """

  use Tuist.MCP.Tool,
    name: "delete_account_image",
    title: "Delete Account Image",
    read_only_hint: false,
    destructive_hint: true,
    schema: %{
      "type" => "object",
      "properties" => %{
        "account_handle" => Tuist.MCP.Components.Tools.ImageTools.account_handle_property(),
        "image_id" => Tuist.MCP.Components.Tools.ImageTools.image_id_property()
      },
      "required" => ["account_handle", "image_id"],
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{"deleted" => %{"type" => "boolean"}},
      "required" => ["deleted"],
      "additionalProperties" => false
    }

  alias Tuist.Images
  alias Tuist.MCP.Components.Tools.ImageTools
  alias Tuist.MCP.Tool, as: MCPTool

  @impl EMCP.Tool
  def description,
    do:
      "Delete an account image after user confirmation. Refused while its build is active or a runner profile uses it. Requires account administrator permission; early access."

  @impl EMCP.Tool
  def call(conn, arguments) do
    with :ok <- MCPTool.validate_input(__MODULE__, arguments),
         {:ok, account} <- ImageTools.authorize_account(arguments, conn.assigns),
         :ok <- delete(account, arguments["image_id"]) do
      MCPTool.json_response(%{deleted: true}, __MODULE__)
    else
      {:error, message} -> EMCP.Tool.error(message)
    end
  end

  defp delete(account, id) do
    case Images.delete(account, id) do
      :ok -> :ok
      {:error, :not_found} -> {:error, "Image not found."}
      {:error, :build_in_progress} -> {:error, "Wait for the image build to finish before deleting it."}
      {:error, :in_use} -> {:error, "A runner profile uses this image. Change the profile first."}
    end
  end
end
