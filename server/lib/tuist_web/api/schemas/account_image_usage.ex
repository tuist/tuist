defmodule TuistWeb.API.Schemas.AccountImageUsage do
  @moduledoc """
  The runner jobs and sandboxes that ran an account image, by day.
  """

  alias OpenApiSpex.Schema

  require OpenApiSpex

  OpenApiSpex.schema(%{
    title: "AccountImageUsage",
    type: :object,
    properties: %{
      days: %Schema{type: :integer, description: "Days reported, including today."},
      jobs: %Schema{type: :integer, description: "Runner jobs over the reported days."},
      sandboxes: %Schema{type: :integer, description: "Sandboxes over the reported days."},
      last_used_at: %Schema{
        type: :string,
        format: :"date-time",
        nullable: true,
        description: "When a runner job or sandbox last started from the image, at any time; null if never."
      },
      daily: %Schema{
        type: :array,
        description: "One entry per day (UTC), oldest first.",
        items: %Schema{
          type: :object,
          properties: %{
            date: %Schema{type: :string, format: :date},
            jobs: %Schema{type: :integer},
            sandboxes: %Schema{type: :integer}
          },
          required: [:date, :jobs, :sandboxes]
        }
      }
    },
    required: [:days, :jobs, :sandboxes, :last_used_at, :daily]
  })
end
