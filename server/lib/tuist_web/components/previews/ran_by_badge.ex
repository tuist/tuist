defmodule TuistWeb.Previews.RanByBadge do
  @moduledoc """
  A component used to render a badge indicating who ran the preview.
  """
  use Phoenix.Component
  use Noora

  alias Tuist.AppBuilds.Preview

  attr :preview, :map, required: true

  def preview_ran_by_badge_cell(assigns) do
    ~H"""
    <%= if Preview.created_from_ci?(@preview) do %>
      <.badge_cell label="CI" icon="settings" color="information" style="light-fill" />
    <% else %>
      <.badge_cell
        label={uploader(@preview)}
        icon="user"
        color="primary"
        style="light-fill"
      />
    <% end %>
    """
  end

  defp uploader(preview) do
    case Preview.author_account(preview) do
      %{name: name} -> name
      _ when is_integer(preview.created_by_user_id) -> "user:#{preview.created_by_user_id}"
      _ -> "?"
    end
  end
end
