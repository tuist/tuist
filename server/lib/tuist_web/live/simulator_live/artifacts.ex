defmodule TuistWeb.SimulatorLive.Artifacts do
  @moduledoc """
  The Artifacts tab of a cloud simulator's page: its kept screenshots and
  recordings (`Tuist.Sandboxes.SimulatorArtifacts`), newest first, each shown
  inline (a recording plays in the page) with a download link. It is all a
  page shows once the simulator is gone.
  """
  use TuistWeb, :html
  use Noora

  import TuistWeb.SandboxesLive, only: [relative_time: 1, time: 1]

  alias Tuist.Sandboxes.SimulatorArtifacts

  @doc "Each artifact with its signed `view_url` and `download_url`, for `list/1`."
  def entries(artifacts, account) do
    Enum.map(artifacts, fn artifact ->
      %{
        artifact: artifact,
        view_url: SimulatorArtifacts.url(artifact, account),
        download_url: SimulatorArtifacts.url(artifact, account, download: true)
      }
    end)
  end

  attr :entries, :list, required: true
  attr :count, :integer, required: true, doc: "How many the simulator kept; `entries` may be fewer."

  def list(assigns) do
    ~H"""
    <.card
      id="simulator-artifacts-card"
      title={
        if @count > 0,
          do: "#{dgettext("dashboard_sandboxes", "Artifacts")} · #{@count}",
          else: dgettext("dashboard_sandboxes", "Artifacts")
      }
      icon="photo"
      data-part="artifacts-card"
    >
      <.card_section>
        <div :if={@entries == []} data-part="artifacts-empty">
          <.table_empty_state
            icon="photo"
            title={dgettext("dashboard_sandboxes", "No artifacts yet")}
            subtitle={
              dgettext(
                "dashboard_sandboxes",
                "Screenshots and recordings taken with tuist simulator screenshot and record, the API or MCP, or Save screenshot here appear here."
              )
            }
          />
        </div>
        <ul :if={@entries != []} id="simulator-artifacts" data-part="artifacts">
          <li
            :for={entry <- @entries}
            id={"simulator-artifact-#{entry.artifact.id}"}
            data-part="artifact"
            data-kind={entry.artifact.kind}
          >
            <a
              :if={entry.artifact.kind == :screenshot}
              href={entry.view_url}
              target="_blank"
              rel="noopener noreferrer"
              data-part="preview"
            >
              <img
                src={entry.view_url}
                alt={dgettext("dashboard_sandboxes", "Screenshot")}
                loading="lazy"
              />
            </a>
            <video
              :if={entry.artifact.kind == :recording}
              src={entry.view_url <> "#t=0.1"}
              controls
              preload="metadata"
              playsinline
              data-part="preview"
            ></video>
            <div data-part="meta">
              <div data-part="row">
                <.badge
                  label={kind_label(entry.artifact.kind)}
                  color={if entry.artifact.kind == :recording, do: "primary", else: "neutral"}
                  style="light-fill"
                  size="small"
                />
                <span data-part="when" title={time(entry.artifact.inserted_at)}>
                  {relative_time(entry.artifact.inserted_at)}
                </span>
              </div>
              <div data-part="row">
                <span data-part="size">{size(entry.artifact)}</span>
                <.button
                  href={entry.download_url}
                  variant="secondary"
                  size="small"
                  icon_only
                  label={dgettext("dashboard_sandboxes", "Download")}
                  title={dgettext("dashboard_sandboxes", "Download")}
                  aria-label={dgettext("dashboard_sandboxes", "Download")}
                  data-part="download"
                >
                  <.icon name="download" />
                </.button>
              </div>
            </div>
          </li>
        </ul>
        <div :if={length(@entries) < @count} data-part="artifacts-more">
          <.button
            id="simulator-artifacts-load-more"
            variant="secondary"
            size="medium"
            phx-click="load_more_artifacts"
            label={dgettext("dashboard_sandboxes", "Load more")}
          />
        </div>
      </.card_section>
    </.card>
    """
  end

  def kind_label(:screenshot), do: dgettext("dashboard_sandboxes", "Screenshot")
  def kind_label(:recording), do: dgettext("dashboard_sandboxes", "Recording")

  defp size(%{kind: :screenshot, width: w, height: h} = artifact) when is_integer(w) and is_integer(h),
    do: "#{w}×#{h} · #{bytes(artifact.size_bytes)}"

  defp size(artifact), do: bytes(artifact.size_bytes)

  defp bytes(n) when n >= 1_048_576, do: "#{Float.round(n / 1_048_576, 1)} MB"
  defp bytes(n) when n >= 1024, do: "#{div(n, 1024)} KB"
  defp bytes(n), do: "#{n} B"
end
