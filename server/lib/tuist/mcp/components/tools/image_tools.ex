defmodule Tuist.MCP.Components.Tools.ImageTools do
  @moduledoc false

  alias Tuist.FeatureFlags
  alias Tuist.Images
  alias Tuist.MCP.Tool, as: MCPTool

  # Same boundary as the REST API: account administration plus the
  # early-access flag.
  def authorize_account(arguments, assigns) do
    with {:ok, account} <- MCPTool.resolve_and_authorize_account(arguments, assigns, :images_update, :account) do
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
        "source" =>
          Map.put(
            nullable_string,
            "description",
            "The digest-pinned OCI image reference; null until a Dockerfile image's first build pushed it."
          ),
        "dockerfile" =>
          Map.put(
            nullable_string,
            "description",
            "The Dockerfile Tuist builds the image from; null when registered by source."
          ),
        "source_ref" =>
          Map.put(nullable_string, "description", "The tag source was resolved from; null when registered by digest."),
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
        "build_phase" =>
          Map.put(
            nullable_string,
            "description",
            "While building: queued, building (the Dockerfile) or converting. Its builds and their output are in list_account_image_builds and get_account_image_build."
          ),
        "pending_update" => %{
          "type" => ["object", "null"],
          "description" =>
            "A new source being built for the image (update_account_image). The image keeps running source until the update converts, then takes it over; a failed update stays here until the next one.",
          "properties" => %{
            "source" => nullable_string,
            "source_ref" => nullable_string,
            "dockerfile" => nullable_string,
            "state" => %{"type" => "string"},
            "build_id" => nullable_string,
            "build_error" => nullable_string,
            "build_message" => nullable_string,
            "build_phase" => nullable_string
          },
          "required" => [
            "source",
            "source_ref",
            "dockerfile",
            "state",
            "build_id",
            "build_error",
            "build_message",
            "build_phase"
          ],
          "additionalProperties" => false
        },
        "used_by" => %{
          "type" => "array",
          "description" =>
            "The runner profiles and agent environments that run the image. It can't be deleted while any use it.",
          "items" => %{
            "type" => "object",
            "properties" => %{
              "kind" => %{"type" => "string", "enum" => ["runner_profile", "agent_environment"]},
              "id" => %{"type" => "integer"},
              "name" => %{"type" => "string"}
            },
            "required" => ["kind", "id", "name"],
            "additionalProperties" => false
          }
        },
        "inserted_at" => %{"type" => "string"},
        "updated_at" => %{"type" => "string"}
      },
      "required" => [
        "used_by",
        "id",
        "name",
        "source",
        "source_ref",
        "dockerfile",
        "target_platform",
        "state",
        "sandbox_template",
        "build_id",
        "build_error",
        "build_message",
        "build_phase",
        "pending_update",
        "inserted_at",
        "updated_at"
      ],
      "additionalProperties" => false
    }
  end

  def build_schema(with_log?) do
    nullable_string = %{"type" => ["string", "null"]}

    properties = %{
      "build_id" => %{"type" => "string"},
      "kind" => %{"type" => "string", "enum" => ["build", "update"]},
      "source" => nullable_string,
      "dockerfile" => nullable_string,
      "state" => %{"type" => "string", "enum" => ["queued", "building", "converting", "converted", "failed"]},
      "build_error" => nullable_string,
      "build_message" => nullable_string,
      "requested_at" => %{"type" => "string"},
      "finished_at" => nullable_string
    }

    required = Map.keys(properties)
    properties = if with_log?, do: Map.put(properties, "log", nullable_string), else: properties
    required = if with_log?, do: ["log" | required], else: required

    %{"type" => "object", "properties" => properties, "required" => required, "additionalProperties" => false}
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
      MCPTool.json_response(%{images: Images.serialize_all(account)}, __MODULE__)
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
            "A docker.io or ghcr.io reference by tag (docker.io/library/ubuntu:24.04, or ubuntu:24.04) or pinned by SHA-256 digest. A tag is resolved to its current digest at registration. It must be anonymously pullable and linux/amd64. Pass this or dockerfile."
        },
        "dockerfile" => %{
          "type" => "string",
          "description" =>
            "A Dockerfile, up to 64 KiB, for Tuist to build instead of a source. It builds with no context (no COPY of local files), in an isolated VM with public internet access; the result becomes the image's source."
        }
      },
      "required" => ["account_handle", "name"],
      "additionalProperties" => false
    },
    output_schema: Tuist.MCP.Components.Tools.ImageTools.image_schema()

  alias Tuist.Images
  alias Tuist.MCP.Components.Tools.ImageTools
  alias Tuist.MCP.Tool, as: MCPTool

  @impl EMCP.Tool
  def description,
    do:
      "Register an OCI image on an account, by tag or digest (a tag is pinned to its current digest), or a Dockerfile for Tuist to build. Registration doesn't pull, build or check it; call build_account_image next. Repeating the same name and source returns the same image, and a name can't point to another source. At most 20 images per account. Requires account administrator permission; early access."

  @impl EMCP.Tool
  def call(conn, arguments) do
    with :ok <- MCPTool.validate_input(__MODULE__, arguments),
         {:ok, account} <- ImageTools.authorize_account(arguments, conn.assigns) do
      case Images.register(
             account,
             Map.take(arguments, ["name", "source", "dockerfile"]),
             MCPTool.authenticated_subject(conn.assigns)
           ) do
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
         {:ok, image} <- build(account, arguments["image_id"], MCPTool.authenticated_subject(conn.assigns)) do
      MCPTool.json_response(Images.serialize(image), __MODULE__)
    else
      {:error, message} -> EMCP.Tool.error(message)
    end
  end

  defp build(account, id, actor) do
    case Builds.request(account, id, actor) do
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
         :ok <- delete(account, arguments["image_id"], MCPTool.authenticated_subject(conn.assigns)) do
      MCPTool.json_response(%{deleted: true}, __MODULE__)
    else
      {:error, message} -> EMCP.Tool.error(message)
    end
  end

  defp in_use_message({:ok, image}), do: image |> Images.references_of() |> Images.in_use_message()

  defp delete(account, id, actor) do
    case Images.delete(account, id, actor) do
      :ok -> :ok
      {:error, :not_found} -> {:error, "Image not found."}
      {:error, :build_in_progress} -> {:error, "Wait for the image build to finish before deleting it."}
      {:error, :in_use} -> {:error, account |> Images.get(id) |> in_use_message()}
    end
  end
end

defmodule Tuist.MCP.Components.Tools.UpdateAccountImage do
  @moduledoc """
  Update an account image to a new source.
  """

  use Tuist.MCP.Tool,
    name: "update_account_image",
    title: "Update Account Image",
    read_only_hint: false,
    destructive_hint: true,
    schema: %{
      "type" => "object",
      "properties" => %{
        "account_handle" => Tuist.MCP.Components.Tools.ImageTools.account_handle_property(),
        "image_id" => Tuist.MCP.Components.Tools.ImageTools.image_id_property(),
        "source" => %{
          "type" => "string",
          "description" =>
            "The new docker.io or ghcr.io reference, by tag or digest. Omit it and dockerfile to resolve the image's source_ref tag again, or build its Dockerfile again. It must be anonymously pullable and linux/amd64."
        },
        "dockerfile" => %{
          "type" => "string",
          "description" => "A new Dockerfile to build instead of a source, up to 64 KiB."
        }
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
      "Build a new source for an account image, keeping its name and ID; without a source, its tag (source_ref) is resolved again. The image keeps running its current source until the new one converts; then runner profiles run it on their next job and agent environments boot it on their next session. Poll get_account_image until pending_update is gone or failed. An image that never converted (registered, or failed on its first build) takes the new source or Dockerfile in place and builds it; poll its state instead. Confirm with the user first, since it changes what their jobs and sessions run. Requires account administrator permission; early access."

  @impl EMCP.Tool
  def call(conn, arguments) do
    with :ok <- MCPTool.validate_input(__MODULE__, arguments),
         {:ok, account} <- ImageTools.authorize_account(arguments, conn.assigns),
         {:ok, image} <- update(account, arguments, MCPTool.authenticated_subject(conn.assigns)) do
      MCPTool.json_response(Images.serialize(image), __MODULE__)
    else
      {:error, message} -> EMCP.Tool.error(message)
    end
  end

  defp update(account, %{"image_id" => id} = arguments, subject) do
    case Images.update_source(account, id, %{source: arguments["source"], dockerfile: arguments["dockerfile"]}, subject) do
      {:ok, image} -> {:ok, image}
      {:error, %Ecto.Changeset{} = changeset} -> {:error, Images.registration_error_message(changeset)}
      {:error, :not_found} -> {:error, "Image not found."}
      {:error, :builds_disabled} -> {:error, "Image builds are not enabled."}
      {:error, :build_in_progress} -> {:error, "An image build is already active for this account."}
    end
  end
end

defmodule Tuist.MCP.Components.Tools.ListAccountImageVersions do
  @moduledoc """
  List the sources an account image converted, newest first.
  """

  use Tuist.MCP.Tool,
    name: "list_account_image_versions",
    title: "List Account Image Versions",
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
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "versions" => %{
          "type" => "array",
          "items" => %{
            "type" => "object",
            "properties" => %{
              "id" => %{"type" => "string"},
              "source" => %{"type" => "string"},
              "sandbox_template" => %{"type" => ["string", "null"]},
              "build_id" => %{"type" => "string"},
              "current" => %{"type" => "boolean"},
              "converted_at" => %{"type" => "string"}
            },
            "required" => ["id", "source", "sandbox_template", "build_id", "current", "converted_at"],
            "additionalProperties" => false
          }
        }
      },
      "required" => ["versions"],
      "additionalProperties" => false
    }

  alias Tuist.Images
  alias Tuist.MCP.Components.Tools.ImageTools
  alias Tuist.MCP.Tool, as: MCPTool

  @impl EMCP.Tool
  def description,
    do:
      "List the sources an account image converted, newest first: its first build and each update that replaced its source. `current` marks the one it runs now. A building or failed update is the image's pending_update, not a version. Requires account administrator permission; early access."

  @impl EMCP.Tool
  def call(conn, arguments) do
    with :ok <- MCPTool.validate_input(__MODULE__, arguments),
         {:ok, account} <- ImageTools.authorize_account(arguments, conn.assigns),
         {:ok, image} <- ImageTools.fetch(account, arguments["image_id"]) do
      MCPTool.json_response(%{versions: Images.serialize_versions(image)}, __MODULE__)
    else
      {:error, message} -> EMCP.Tool.error(message)
    end
  end
end

defmodule Tuist.MCP.Components.Tools.GetAccountImageUsage do
  @moduledoc """
  Show how many runner jobs and sandboxes ran an account image.
  """

  use Tuist.MCP.Tool,
    name: "get_account_image_usage",
    title: "Get Account Image Usage",
    read_only_hint: true,
    schema: %{
      "type" => "object",
      "properties" => %{
        "account_handle" => Tuist.MCP.Components.Tools.ImageTools.account_handle_property(),
        "image_id" => Tuist.MCP.Components.Tools.ImageTools.image_id_property(),
        "days" => %{
          "type" => "integer",
          "minimum" => 1,
          "maximum" => 90,
          "description" => "Days to report, including today. Default 14."
        }
      },
      "required" => ["account_handle", "image_id"],
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "days" => %{"type" => "integer"},
        "jobs" => %{"type" => "integer"},
        "sandboxes" => %{"type" => "integer"},
        "last_used_at" => %{"type" => ["string", "null"]},
        "daily" => %{
          "type" => "array",
          "items" => %{
            "type" => "object",
            "properties" => %{
              "date" => %{"type" => "string"},
              "jobs" => %{"type" => "integer"},
              "sandboxes" => %{"type" => "integer"}
            },
            "required" => ["date", "jobs", "sandboxes"],
            "additionalProperties" => false
          }
        }
      },
      "required" => ["days", "jobs", "sandboxes", "last_used_at", "daily"],
      "additionalProperties" => false
    }

  alias Tuist.Images
  alias Tuist.MCP.Components.Tools.ImageTools
  alias Tuist.MCP.Tool, as: MCPTool

  @impl EMCP.Tool
  def description,
    do:
      "Runner jobs and sandboxes started from any version of an account image on each of the last `days` days (UTC), their totals, and when it was last used at any time. Use it to find unused images before deleting them. Requires account administrator permission; early access."

  @impl EMCP.Tool
  def call(conn, arguments) do
    with :ok <- MCPTool.validate_input(__MODULE__, arguments),
         {:ok, account} <- ImageTools.authorize_account(arguments, conn.assigns),
         {:ok, image} <- ImageTools.fetch(account, arguments["image_id"]) do
      MCPTool.json_response(Images.usage_summary(image, Map.get(arguments, "days", 14)), __MODULE__)
    else
      {:error, message} -> EMCP.Tool.error(message)
    end
  end
end

defmodule Tuist.MCP.Components.Tools.ListAccountImageBuilds do
  @moduledoc """
  List an account image's builds.
  """

  use Tuist.MCP.Tool,
    name: "list_account_image_builds",
    title: "List Account Image Builds",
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
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "builds" => %{"type" => "array", "items" => Tuist.MCP.Components.Tools.ImageTools.build_schema(false)}
      },
      "required" => ["builds"],
      "additionalProperties" => false
    }

  alias Tuist.Images.Builds
  alias Tuist.MCP.Components.Tools.ImageTools
  alias Tuist.MCP.Tool, as: MCPTool

  @impl EMCP.Tool
  def description,
    do:
      "An account image's latest 20 builds, its first and its updates', newest first: state (queued, building the Dockerfile, converting, converted or failed), what each built, and why it failed. Read one's output with get_account_image_build. Requires account administrator permission; early access."

  @impl EMCP.Tool
  def call(conn, arguments) do
    with :ok <- MCPTool.validate_input(__MODULE__, arguments),
         {:ok, account} <- ImageTools.authorize_account(arguments, conn.assigns),
         {:ok, image} <- ImageTools.fetch(account, arguments["image_id"]) do
      MCPTool.json_response(%{builds: Enum.map(Builds.list(image), &Builds.serialize/1)}, __MODULE__)
    else
      {:error, message} -> EMCP.Tool.error(message)
    end
  end
end

defmodule Tuist.MCP.Components.Tools.GetAccountImageBuild do
  @moduledoc """
  Show one of an account image's builds with its output.
  """

  use Tuist.MCP.Tool,
    name: "get_account_image_build",
    title: "Get Account Image Build",
    read_only_hint: true,
    schema: %{
      "type" => "object",
      "properties" => %{
        "account_handle" => Tuist.MCP.Components.Tools.ImageTools.account_handle_property(),
        "image_id" => Tuist.MCP.Components.Tools.ImageTools.image_id_property(),
        "build_id" => %{
          "type" => "string",
          "description" => "A build from list_account_image_builds. Default: the image's latest build."
        }
      },
      "required" => ["account_handle", "image_id"],
      "additionalProperties" => false
    },
    output_schema: Tuist.MCP.Components.Tools.ImageTools.build_schema(true)

  alias Tuist.Images.Builds
  alias Tuist.MCP.Components.Tools.ImageTools
  alias Tuist.MCP.Tool, as: MCPTool

  @impl EMCP.Tool
  def description,
    do:
      "One build of an account image, by default its latest, with the last 256 KiB of its Dockerfile build's output in log: live while the Dockerfile builds, kept once it ends; null for images from a public source. Read it to explain a failed build or to follow a running one. Requires account administrator permission; early access."

  @impl EMCP.Tool
  def call(conn, arguments) do
    with :ok <- MCPTool.validate_input(__MODULE__, arguments),
         {:ok, account} <- ImageTools.authorize_account(arguments, conn.assigns),
         {:ok, image} <- ImageTools.fetch(account, arguments["image_id"]),
         {:ok, build} <- fetch_build(image, arguments["build_id"]) do
      MCPTool.json_response(Builds.serialize(build, log: true), __MODULE__)
    else
      {:error, message} -> EMCP.Tool.error(message)
    end
  end

  defp fetch_build(image, nil) do
    case Builds.list(image) do
      [build | _] -> {:ok, build}
      [] -> {:error, "The image has not been built yet."}
    end
  end

  defp fetch_build(image, build_id) do
    case Builds.get(image, build_id) do
      {:ok, build} -> {:ok, build}
      {:error, :not_found} -> {:error, "Build not found."}
    end
  end
end

defmodule Tuist.MCP.Components.Tools.SetAgentEnvironmentImage do
  @moduledoc """
  Choose the account image a Linux agent environment's sessions boot.
  """

  use Tuist.MCP.Tool,
    name: "set_agent_environment_image",
    title: "Set Agent Environment Image",
    read_only_hint: false,
    destructive_hint: false,
    schema: %{
      "type" => "object",
      "properties" => %{
        "account_handle" => Tuist.MCP.Components.Tools.ImageTools.account_handle_property(),
        "environment_id" => %{
          "type" => "integer",
          "description" => "The agent environment's ID, such as one from list_claude_environments."
        },
        "account_image_id" => %{
          "type" => ["string", "null"],
          "description" => "A converted account image (list_account_images), or null for the default template."
        }
      },
      "required" => ["account_handle", "environment_id", "account_image_id"],
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "id" => %{"type" => "integer"},
        "name" => %{"type" => ["string", "null"]},
        "kind" => %{"type" => "string"},
        "account_image_id" => %{"type" => ["string", "null"]}
      },
      "required" => ["id", "name", "kind", "account_image_id"],
      "additionalProperties" => false
    }

  alias Tuist.FeatureFlags
  alias Tuist.MCP.Tool, as: MCPTool
  alias Tuist.Sandboxes

  @impl EMCP.Tool
  def description,
    do:
      "Choose the account image a Linux agent environment (Claude, Claude Code or Gemini) boots for its new sessions, or null to go back to the default template, like the image picker in Settings → Integrations. Running sessions keep their image. Confirm with the user first. Requires permission to manage the account's agent integrations; early access."

  @impl EMCP.Tool
  def call(conn, arguments) do
    with :ok <- MCPTool.validate_input(__MODULE__, arguments),
         {:ok, account} <-
           MCPTool.resolve_and_authorize_account(arguments, conn.assigns, :agent_integrations_update, :account),
         true <- FeatureFlags.account_images_enabled?(account) || {:error, "Account images are not enabled."},
         {:ok, environment} <- fetch(account, arguments["environment_id"]),
         true <- environment.platform == :linux || {:error, "Only Linux environments boot account images."},
         {:ok, environment} <-
           Sandboxes.update_agent_environment(environment, %{account_image_id: arguments["account_image_id"]}) do
      MCPTool.json_response(Map.take(environment, [:id, :name, :kind, :account_image_id]), __MODULE__)
    else
      {:error, %Ecto.Changeset{} = changeset} -> EMCP.Tool.error(error_message(changeset))
      {:error, message} -> EMCP.Tool.error(message)
    end
  end

  defp fetch(account, id) do
    case Sandboxes.get_agent_environment(account, id) do
      {:ok, environment} -> {:ok, environment}
      {:error, :not_found} -> {:error, "Agent environment not found."}
    end
  end

  defp error_message(changeset) do
    changeset
    |> Tuist.Ecto.Utils.errors_on()
    |> Enum.map_join("; ", fn {field, messages} -> "#{field} #{Enum.join(messages, ", ")}" end)
  end
end
