defmodule Atlas.Documents.SignatureOCR do
  @moduledoc false

  # A missing font mapping can turn visible signer fields into control codes.
  # A blank field is not evidence of this and must never be filled by OCR.
  @damaged ~r/[\x00-\x08\x0b\x0e-\x1f\x{80}-\x{9f}\x{fffd}]/u
  @field ~r/^\h*(print name|date):\s*+([^\r\n]+)/imu

  def recover(path, sheets) do
    sheets
    |> Enum.reject(fn {text, _} -> String.trim(text) == "" end)
    |> Enum.reverse()
    |> case do
      [{record, page}, {second, last}, {first, prior} | _] when page == last + 1 and last == prior + 1 ->
        if String.starts_with?(String.trim(record), "Electronic Record of Contracts") do
          {%{}, verify_record(path, first, second, record, prior)}
        else
          {repair_fields(path, sheets), nil}
        end

      _ ->
        {repair_fields(path, sheets), nil}
    end
  end

  # The text layer can omit the entire signature overlay. Do not fill blank
  # fields. Check the rendered blocks against the record in the same signed PDF.
  @rendered ~r/customer signature: [^:]{2,120} print name: ([\p{L} .’'-]+) print title: [^:]+ company: date: (\d{1,2}\/\d{1,2}\/\d{4}) tuist gmbh signature: [^:]{2,120} print name: ([\p{L} .’'-]+) print title: [^:]+ date: (\d{1,2}\/\d{1,2}\/\d{4})$/u
  @entry ~r/^\h*([\p{L} .’'-]+?)\h+Signer ID:\s*[a-f0-9-]{36}\s+Email:\s*\S+\s+Date \/ Time:\s*(\w+ \d{1,2}, \d{4}) at /imu
  defp verify_record(path, first, second, record, prior) do
    with true <- first =~ ~r/CUSTOMER\s+Signature:\s+Print name:\s+Print title:\s*$/i,
         true <- second =~ ~r/^\s*Company:\s+Date:\s+Tuist GmbH\s+Signature:\s+Print name:\s+Print title:\s+Date:\s*$/i,
         [_, id] <- Regex.run(~r/Inbound Contract \([^)]*\)\s+([a-f0-9-]{36})/i, record),
         [[_, seller, sold], [_, buyer, bought]] <- Regex.scan(@entry, record),
         true <- whole_file_signed?(path),
         {:ok, left} <- read_page(path, prior),
         {:ok, right} <- read_page(path, prior + 1),
         rendered = String.replace(String.downcase(left <> " " <> right), ~r/\s+/u, " ") |> String.trim(),
         [_, customer, date1, supplier, date2] <- Regex.run(@rendered, rendered),
         true <- customer != supplier and customer == String.downcase(buyer) and supplier == String.downcase(seller),
         true <- date_matches?(date1, bought) and date_matches?(date2, sold) do
      String.downcase(id)
    else
      _ -> nil
    end
  end

  defp date_matches?(rendered, recorded) do
    [month, day, year] = rendered |> String.split("/") |> Enum.map(&String.to_integer/1)

    case Date.new(year, month, day) do
      {:ok, date} -> Calendar.strftime(date, "%b %-d, %Y") == recorded
      _ -> false
    end
  end

  # Integrity and coverage only. This does not authenticate the certificate holder.
  defp whole_file_signed?(path) do
    with executable when is_binary(executable) <- System.find_executable("pdfsig"),
         {output, 0} <- MuonTrap.cmd(executable, ["-nocert", path], timeout: 5000, stderr_to_stdout: true) do
      length(Regex.scan(~r/^Signature #/m, output)) == 1 and
        output =~ ~r/\n\h*- Total document signed\s+- Signature Validation: Signature is Valid\.\s*\z/
    else
      _ -> false
    end
  end

  defp repair_fields(path, sheets) do
    sheets
    |> Stream.filter(fn {text, _} -> text =~ ~r/\bsignature\s*:/i and text =~ @damaged end)
    |> Stream.map(fn {text, number} -> {number, text, fields(text)} end)
    |> Stream.filter(fn {_, _, fields} -> Enum.any?(fields, fn {_, value, _} -> value =~ @damaged end) end)
    |> Enum.take(2)
    |> Enum.reduce(%{}, fn {number, text, native}, acc ->
      case read_page(path, number) do
        {:ok, ocr} -> merge_fields(acc, number, text, native, fields(ocr))
        _ -> acc
      end
    end)
  end

  defp read_page(path, number) do
    with renderer when is_binary(renderer) <- System.find_executable("pdftoppm"),
         reader when is_binary(reader) <- System.find_executable("tesseract"),
         {:ok, dir} <- Briefly.create(directory: true),
         prefix = Path.join(dir, "page"),
         args = ["-f", to_string(number), "-singlefile", "-scale-to", "2800", "-png", path, prefix],
         {_, 0} <- MuonTrap.cmd(renderer, args, timeout: 5000, stderr_to_stdout: true),
         {_, 0} <-
           MuonTrap.cmd(reader, [prefix <> ".png", prefix, "--psm", "6"],
             timeout: 8000,
             env: [{"OMP_THREAD_LIMIT", "1"}],
             stderr_to_stdout: true
           ) do
      File.read(prefix <> ".txt")
    else
      _ -> :error
    end
  end

  defp fields(text) do
    for [_, label, value] <- Regex.scan(@field, text, return: :index) do
      {String.downcase(:binary.part(text, label)), :binary.part(text, value), value}
    end
  end

  # Never borrow a field from another page or a shifted signature block.
  defp merge_fields(acc, number, text, native, ocr) do
    if Enum.map(native, &elem(&1, 0)) == Enum.map(ocr, &elem(&1, 0)) do
      repaired = native |> Enum.zip(ocr) |> Enum.reverse() |> Enum.reduce(text, &repair/2)
      if repaired == text, do: acc, else: Map.put(acc, number, repaired)
    else
      acc
    end
  end

  defp repair({{label, original, {offset, size}}, {_, candidate, _}}, text) do
    if original =~ @damaged and valid?(label, original, candidate) do
      <<before::binary-size(^offset), _::binary-size(^size), rest::binary>> = text
      before <> candidate <> rest
    else
      text
    end
  end

  defp valid?("print name", original, candidate) do
    candidate =~ ~r/^[\p{L}.’'-]+(?: +[\p{L}.’'-]+){1,7}$/u and
      not (original =~ ~r/\b(?:pending|unsigned|tbd|not signed)\b/i) and
      preserves_letters?(original, candidate)
  end

  defp valid?("date", original, candidate) do
    not (original =~ ~r/[\p{L}\d]/u) and candidate =~ ~r/^\d[\p{L}\d.\/: |,-]{5,100}$/u
  end

  defp preserves_letters?(original, candidate) do
    if original =~ ~r/\p{L}/u do
      left = String.codepoints(original)
      right = String.codepoints(candidate)
      length(left) == length(right) and Enum.zip(left, right) |> Enum.all?(fn {a, b} -> a == b or a =~ @damaged end)
    else
      true
    end
  end
end
