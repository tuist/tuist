defmodule Tuist.Runners.GitLab.LogParser do
  @moduledoc """
  Converts GitLab section markers to timestamps without exposing control records in job logs.

  The markers are also where a GitLab job's steps start and end, and they
  are stripped from the stored message, so each row keeps them as step
  markers for `Tuist.Runners.JobSteps.record_from_log/3`: `start:<name>`
  for a section start (named by the header it prints, or the section's
  own name when it prints none) and for each script command the runner
  echoes (`$ <command>`), and `end` for a section end. GitLab Runner's
  own `tuist_waiting_for_runner` section is time spent waiting for a
  machine, not running the job, so it is left out.
  """

  @section ~r/section_(?:start|end):(\d+):[^\r\n]*\r/
  @section_marker ~r/section_(start|end):\d+:([^\r\n\[]*)[^\r\n]*\r/
  @stream_line ~r/^(?:(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?Z) )?[0-9a-fA-F]{2}[OE][ +](.*)$/s
  @erase_line ~r/\x1b\[[0-9;]*K/
  @ansi ~r/\x1b\[[0-9;]*[A-Za-z]/
  # GitLab Runner echoes each script command in bold green before running it.
  @command_echo ~r/^\x1b\[32;1m\$ (.+?)(?:\x1b\[0;m)?$/
  @waiting_section "tuist_waiting_for_runner"

  def parse(lines, first_line_number, fallback_ts) do
    {rows, _} =
      lines
      |> Enum.with_index(first_line_number)
      |> Enum.map_reduce(fallback_ts, fn {line, number}, previous ->
        {line, ts} = parse_stream(line, previous)
        message = line |> String.replace(@section, "") |> String.replace(@erase_line, "") |> String.trim_trailing("\r")
        {%{line_number: number, ts: ts, message: message, step_markers: step_markers(line, message)}, ts}
      end)

    rows
  end

  defp step_markers(line, message) do
    header = @ansi |> Regex.replace(message, "") |> String.trim()

    sections =
      @section_marker
      |> Regex.scan(line, capture: :all_but_first)
      |> Enum.flat_map(fn
        [_kind, @waiting_section] -> []
        ["end", _name] -> ["end"]
        ["start", name] -> ["start:" <> if(header == "", do: name, else: header)]
      end)

    case Regex.run(@command_echo, message, capture: :all_but_first) do
      [command] when sections == [] -> ["start:$ " <> command]
      _ -> sections
    end
  end

  defp parse_stream(line, previous) do
    case Regex.run(@stream_line, line, capture: :all_but_first) do
      [timestamp, message] ->
        case DateTime.from_iso8601(timestamp) do
          {:ok, time, _} -> {message, with_precision(time)}
          _ -> {message, section_timestamp(message, previous)}
        end

      _ ->
        {line, section_timestamp(line, previous)}
    end
  end

  defp section_timestamp(line, previous) do
    with [seconds] <- Regex.run(@section, line, capture: :all_but_first),
         {:ok, time} <- DateTime.from_unix(String.to_integer(seconds)) do
      with_precision(time)
    else
      _ -> previous
    end
  end

  defp with_precision(%DateTime{microsecond: {usec, _}} = time), do: %{time | microsecond: {usec, 6}}
end
