defmodule Noora.Checkbox do
  @moduledoc """
  An input checkbox.

  ## Example

  ```elixir
  <.checkbox label="I agree to the terms" />
  ```
  """

  use Phoenix.Component

  import Noora.CheckboxControl
  import Noora.Icon
  import Noora.Tooltip

  alias Phoenix.HTML.FormField

  attr(:label, :string, required: true, doc: "The label of the checkbox.")
  attr(:description, :string, default: nil, doc: "An optional description.")

  attr(:tooltip, :string,
    default: nil,
    doc: "Help text shown in a tooltip from an icon after the label, instead of a description. Requires `id`."
  )

  attr(:indeterminate, :boolean, default: false, doc: "Whether the checkbox is indeterminate.")
  attr(:disabled, :boolean, default: false, doc: "Whether the checkbox is disabled.")
  attr(:id, :string, default: nil, doc: "The id of the checkbox.")
  attr(:name, :string, doc: "The name of the checkbox.")
  attr(:value, :any, doc: "The value used to derive the checked state.")
  attr(:checked, :boolean, doc: "Whether the checkbox is checked.")
  attr(:field, FormField, default: nil, doc: "A Phoenix form field.")
  attr(:tabindex, :integer, default: nil, doc: "Tabindex to add to the checkbox control")

  attr(:multiple, :boolean,
    default: false,
    doc: "Whether the checkbox is part of a multiple checkbox group."
  )

  attr(:rest, :global, doc: "Additional attributes")

  def checkbox(%{field: %FormField{} = field} = assigns) do
    assigns
    |> assign(field: nil, id: assigns.id || field.id)
    |> assign_new(:name, fn -> if assigns.multiple, do: field.name <> "[]", else: field.name end)
    |> assign_new(:value, fn -> field.value end)
    |> checkbox()
  end

  def checkbox(assigns) do
    assigns =
      assigns
      |> assign_new(:name, fn -> nil end)
      |> assign_new(:checked, fn ->
        Phoenix.HTML.Form.normalize_value("checkbox", assigns[:value])
      end)

    ~H"""
    <div
      id={@id}
      name={@name}
      class="noora-checkbox"
      phx-hook="NooraCheckbox"
      data-default-checked={@checked}
      data-indeterminate={@indeterminate}
      data-disabled={@disabled}
      {@rest}
    >
      <label data-part="root">
        <%!-- Submits false while the box is unchecked, as a browser leaves
             an unchecked checkbox out of the form. --%>
        <input :if={@name && !@multiple} type="hidden" name={@name} value="false" />
        <input data-peer data-part="hidden-input" tabindex={@tabindex} />
        <.checkbox_control checked={@checked} indeterminate={@indeterminate} data-part="control" />
        <div>
          <span data-part="label">{@label}</span>
          <span :if={@description} data-part="description">{@description}</span>
        </div>
      </label>
      <%!-- Outside the label, so clicking the icon doesn't toggle the box. --%>
      <div :if={@tooltip} data-part="tooltip">
        <.tooltip id={"#{@id}-tooltip"} title={@tooltip} placement="top-start">
          <:trigger :let={attrs}>
            <span {attrs} tabindex="0" aria-label={@tooltip}><.alert_circle /></span>
          </:trigger>
        </.tooltip>
      </div>
    </div>
    """
  end
end
