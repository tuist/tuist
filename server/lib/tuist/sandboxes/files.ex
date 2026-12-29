defmodule Tuist.Sandboxes.Files do
  @moduledoc """
  Reads and writes one file in a sandbox's guest for the API, without the
  limits of an exec's argument (128 KiB) and output (1 MiB). The bytes travel
  through the account's object storage as an upload (`Uploads`): the server
  stages them and one exec in the guest moves them with `curl`, so both
  platforms take the same path. The exec resumes a paused sandbox, as any
  exec does, and runs as the guest user exec runs as.

  A write creates missing parent directories and renames the downloaded file
  over the target, so a failed write leaves it as it was; an existing file
  keeps its owner and mode. A symbolic link, a non-regular file, a file with
  other hard links, or one whose owner the exec's user cannot give the new
  file is rewritten in place instead, which a failed write can leave partial. The object is
  deleted once the transfer ends; the upload's deletion job covers a caller
  that dies first.
  """
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Uploads

  @timeout_ms 10 * 60 * 1000
  # The URLs outlive the exec only by a margin, so a guest that keeps one
  # cannot put an object back long after the request deleted it.
  @url_ttl_seconds div(@timeout_ms, 1000) + 60

  @not_found 101
  @not_a_file 102
  @no_curl 103
  @transfer_failed 104

  # The value travels as an environment variable; Linux's PATH_MAX bounds it.
  @max_path_bytes 4096

  # A path starting with `-` would read as an option to the commands below.
  @dash_path ~S|case "$p" in -*) p="./$p" ;; esac|

  @write_script """
  p="$TUIST_FILE_PATH"
  #{@dash_path}
  [ -d "$p" ] && exit #{@not_a_file}
  command -v curl >/dev/null 2>&1 || exit #{@no_curl}
  d="$(dirname -- "$p")"
  mkdir -p -- "$d" || exit 1
  t="$(mktemp "$d/.tuist-file.XXXXXX")" || exit 1
  trap 'rm -f -- "$t"' EXIT
  curl -gfsS --retry 3 -o "$t" "$TUIST_FILE_URL" || exit #{@transfer_failed}
  if [ -f "$p" ] && [ ! -L "$p" ]; then
    set -- $(stat -c '%a %u:%g %h' "$p" 2>/dev/null || stat -f '%Lp %u:%g %l' "$p")
    if [ "$3" = 1 ] && chmod "$1" "$t" && chown "$2" "$t" 2>/dev/null; then
      mv -f -- "$t" "$p" || exit 1
    else
      cat -- "$t" > "$p" || exit 1
    fi
  elif [ -e "$p" ] || [ -L "$p" ]; then
    cat -- "$t" > "$p" || exit 1
  else
    chmod "$(printf '%o' $((0666 & ~0$(umask))))" "$t" && mv -f -- "$t" "$p" || exit 1
  fi
  wc -c < "$p"
  """

  # `-g` keeps curl from expanding `[]` and `{}` in the path as a glob, and
  # Azure's Put Blob requires the blob type, which S3 ignores.
  @read_script """
  p="$TUIST_FILE_PATH"
  #{@dash_path}
  [ -e "$p" ] || exit #{@not_found}
  [ -f "$p" ] || exit #{@not_a_file}
  command -v curl >/dev/null 2>&1 || exit #{@no_curl}
  s="$(wc -c < "$p")" || exit 1
  curl -gfsS --retry 3 -H 'x-ms-blob-type: BlockBlob' -T "$p" "$TUIST_FILE_URL" || exit #{@transfer_failed}
  echo $s
  """

  @doc """
  Writes the server's file at `source` to `path` in the sandbox (relative to
  its workspace) and returns the size the guest wrote. `source` is deleted
  once it is in storage, so it does not sit on the server's disk while the
  guest takes as long as the exec allows; `on_source_deleted` is called
  once it is gone, also when storage did not take it.
  """
  def write(account, sandbox, path, source, on_source_deleted \\ fn -> :ok end) do
    with :ok <- validate(path) do
      %{id: id, download_url: url} = Uploads.create(account, sandbox, expires_in: @url_ttl_seconds)

      try do
        with :ok <- put_file(account, sandbox, id, source, on_source_deleted),
             {:ok, size} <- run(sandbox, @write_script, path, url) do
          {:ok, %{path: path, size: size}}
        end
      after
        Uploads.delete(account, sandbox, id)
      end
    end
  end

  @doc """
  Reads the file at `path` in the sandbox and calls `fun` with its size and
  a stream of its content, returning `{:ok, result}` with what `fun`
  returned. A file of zero bytes gets an empty stream without a storage read.
  """
  def read(account, sandbox, path, fun) do
    with :ok <- validate(path) do
      %{id: id, upload_url: url} = Uploads.create(account, sandbox, expires_in: @url_ttl_seconds)

      try do
        with {:ok, size} <- run(sandbox, @read_script, path, url) do
          chunks = if size == 0, do: [], else: Uploads.stream(account, sandbox, id)
          {:ok, fun.(size, chunks)}
        end
      after
        Uploads.delete(account, sandbox, id)
      end
    end
  end

  defp put_file(account, sandbox, id, source, on_source_deleted) do
    result = Uploads.put_file(account, sandbox, id, source)
    File.rm(source)
    on_source_deleted.()

    with {:error, :upload_failed} <- result,
         do: {:error, {:file_transfer_failed, "The account's storage did not take the file. Try again."}}
  end

  defp validate(path) do
    if is_binary(path) and path != "" and byte_size(path) <= @max_path_bytes and String.valid?(path) and
         not String.contains?(path, <<0>>),
       do: :ok,
       else: {:error, :invalid_path}
  end

  defp run(sandbox, script, path, url) do
    env = %{"TUIST_FILE_PATH" => path, "TUIST_FILE_URL" => url}

    case Sandboxes.exec(sandbox, ["/bin/bash", "-c", script], env: env, timeout_ms: @timeout_ms) do
      {:ok, %{exit_code: 0, stdout: stdout}} -> size(stdout)
      {:ok, %{exit_code: @not_found}} -> {:error, {:file_not_found, path}}
      {:ok, %{exit_code: @not_a_file}} -> {:error, {:not_a_file, path}}
      {:ok, %{exit_code: @no_curl}} -> {:error, {:file_transfer_failed, "The sandbox's image has no curl."}}
      {:ok, %{exit_code: 124}} -> {:error, {:file_transfer_failed, "The transfer took over 10 minutes."}}
      {:ok, %{stderr: stderr}} -> {:error, {:file_transfer_failed, stderr}}
      {:error, reason} -> {:error, reason}
    end
  end

  # The guest prints the size, so it is checked before use.
  defp size(stdout) do
    case stdout |> String.trim() |> Integer.parse() do
      {size, ""} when size >= 0 -> {:ok, size}
      _ -> {:error, {:file_transfer_failed, "The sandbox reported no file size."}}
    end
  end
end
