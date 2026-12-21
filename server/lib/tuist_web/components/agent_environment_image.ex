defmodule TuistWeb.Components.AgentEnvironmentImage do
  @moduledoc """
  The image picker on a Linux agent environment's row in Settings →
  Integrations. An environment chooses the account image its new sessions
  boot, as a runner profile chooses its image on its own form, so the image
  page only reports who uses an image. Used by the Claude and Gemini cards;
  `Sandboxes.update_agent_environment/2` checks that the image is built and
  the account's own.
  """
  use TuistWeb, :html
  use Noora

  alias Tuist.FeatureFlags
  alias Tuist.Images
  alias Tuist.Sandboxes

  @doc "The account's images an environment can boot, or [] without the feature."
  def images(account) do
    if FeatureFlags.account_images_enabled?(account),
      do: account |> Images.list() |> Enum.filter(&Images.sandbox_template/1),
      else: []
  end

  @doc """
  Points environment `id` at `image_id` (\"default\" clears it). Returns
  `:ok` or `{:error, message}`.
  """
  def select(account, id, image_id) do
    image_id = if image_id in [nil, "", "default"], do: nil, else: image_id

    with {id, ""} <- Integer.parse(to_string(id)),
         {:ok, environment} <- Sandboxes.get_agent_environment(account, id),
         true <- environment.platform == :linux,
         {:ok, _environment} <- Sandboxes.update_agent_environment(environment, %{account_image_id: image_id}) do
      :ok
    else
      _ -> {:error, dgettext("dashboard_integrations", "The environment could not use this image.")}
    end
  end

  attr :environment, :map, required: true
  attr :images, :list, required: true
  attr :target, :any, required: true

  def image_dropdown(assigns) do
    ~H"""
    <.dropdown
      :if={@environment.platform == :linux and (@images != [] or @environment.account_image_id)}
      id={"environment-image-#{@environment.id}"}
      size="medium"
      label={selected_label(@environment, @images)}
      aria-label={dgettext("dashboard_integrations", "Image")}
    >
      <.menu_item
        value="default"
        label={dgettext("dashboard_integrations", "Ubuntu 24.04")}
        on_click="select_environment_image"
        phx-target={@target}
        phx-value-id={@environment.id}
        phx-value-image="default"
        selected={is_nil(@environment.account_image_id)}
      />
      <.menu_item
        :for={image <- @images}
        value={image.id}
        label={image.name}
        on_click="select_environment_image"
        phx-target={@target}
        phx-value-id={@environment.id}
        phx-value-image={image.id}
        selected={@environment.account_image_id == image.id}
      />
    </.dropdown>
    """
  end

  defp selected_label(%{account_image_id: nil}, _images), do: dgettext("dashboard_integrations", "Ubuntu 24.04")

  defp selected_label(%{account_image_id: id}, images) do
    case Enum.find(images, &(&1.id == id)) do
      nil -> dgettext("dashboard_integrations", "Custom image")
      image -> image.name
    end
  end
end
