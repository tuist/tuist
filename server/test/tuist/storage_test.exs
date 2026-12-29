defmodule Tuist.StorageTest do
  use ExUnit.Case, async: false
  use Mimic

  alias ExAws.Operation.S3
  alias ExAws.S3.Download
  alias Tuist.Accounts.Account
  alias Tuist.Environment
  alias Tuist.Storage
  alias Tuist.Storage.AzureBlob
  alias TuistTestSupport.TelemetryCapture

  setup do
    # Mock ExAws.Config.new to return a proper config that won't try to access instance metadata
    stub(ExAws.Config, :new, fn :s3 ->
      %{
        access_key_id: "test-access-key",
        secret_access_key: "test-secret-key",
        region: "auto",
        host: "fly.storage.tigris.dev",
        scheme: "https://",
        port: 443
      }
    end)

    # Mock Environment.decrypt_secrets to return an empty map
    stub(Environment, :decrypt_secrets, fn -> %{} end)
    :ok
  end

  describe "valid_key_segment?/1" do
    test "accepts single segments, including dots, spaces and non-ASCII characters" do
      for value <- ["AppTests", "App..Core Tests-1.0", "...", ".hidden", "PrüfungTests", "0~vZ3-_kq8Yw=="] do
        assert Storage.valid_key_segment?(value), inspect(value)
      end
    end

    test "refuses separators, dot segments, control characters, invalid UTF-8 and non-strings" do
      for value <- ["", ".", "..", "a/b", "../a", "a\\b", "a\n", "a\0", "a\x7F", <<255>>, nil, 1] do
        refute Storage.valid_key_segment?(value), inspect(value)
      end
    end
  end

  describe "multipart_generate_url/4" do
    test "generates the URL using the ExAws.S3 module and reports the telemetry event" do
      # Given
      url = "https://tuist.io/upload-url"

      event_name =
        Tuist.Telemetry.event_name_storage_multipart_generate_upload_part_presigned_url()

      event_ref =
        :telemetry_test.attach_event_handlers(self(), [event_name])

      upload_id = UUIDv7.generate()
      object_key = UUIDv7.generate()
      part_number = 1
      expires_in = 30
      bucket_name = UUIDv7.generate()
      config = %{test: :config}

      expect(Environment, :s3_bucket_name, fn -> bucket_name end)
      expect(ExAws.Config, :new, fn :s3 -> config end)

      expect(ExAws.S3, :presigned_url, fn ^config,
                                          :put,
                                          ^bucket_name,
                                          ^object_key,
                                          [
                                            query_params: [
                                              {"partNumber", ^part_number},
                                              {"uploadId", ^upload_id}
                                            ],
                                            expires_in: ^expires_in
                                          ] ->
        {:ok, url}
      end)

      # When/Then
      assert Storage.multipart_generate_url(object_key, upload_id, part_number, :test, expires_in: expires_in) == url

      assert_received {^event_name, ^event_ref, %{},
                       %{
                         object_key: ^object_key,
                         upload_id: ^upload_id,
                         part_number: ^part_number
                       }}
    end

    test "generates the URL using the ExAws.S3 module and reports the telemetry event when content_length is provided" do
      # Given
      url = "https://tuist.io/upload-url"

      event_name =
        Tuist.Telemetry.event_name_storage_multipart_generate_upload_part_presigned_url()

      event_ref =
        :telemetry_test.attach_event_handlers(self(), [event_name])

      upload_id = UUIDv7.generate()
      object_key = UUIDv7.generate()
      part_number = 1
      expires_in = 30
      bucket_name = UUIDv7.generate()
      config = %{test: :config}

      expect(Environment, :s3_bucket_name, fn -> bucket_name end)
      expect(ExAws.Config, :new, fn :s3 -> config end)

      expect(ExAws.S3, :presigned_url, fn ^config,
                                          :put,
                                          ^bucket_name,
                                          ^object_key,
                                          [
                                            query_params: [
                                              {"partNumber", ^part_number},
                                              {"uploadId", ^upload_id}
                                            ],
                                            expires_in: ^expires_in
                                          ] ->
        {:ok, url}
      end)

      # When/Then
      assert Storage.multipart_generate_url(object_key, upload_id, part_number, :test,
               expires_in: expires_in,
               content_length: 300
             ) == url

      assert_received {^event_name, ^event_ref, %{},
                       %{
                         object_key: ^object_key,
                         upload_id: ^upload_id,
                         part_number: ^part_number
                       }}
    end
  end

  describe "multipart_complete_upload/3" do
    test "completes the upload using the Ex.Aws module and sends the right telemetry event" do
      # Given
      event_name =
        Tuist.Telemetry.event_name_storage_multipart_complete_upload()

      event_ref =
        :telemetry_test.attach_event_handlers(self(), [event_name])

      bucket_name = UUIDv7.generate()
      upload_id = UUIDv7.generate()
      object_key = UUIDv7.generate()
      parts = [{1, "etag-1"}, {2, "etag-2"}]
      config = %{test: :config}

      expect(Environment, :s3_bucket_name, fn -> bucket_name end)
      expect(ExAws.Config, :new, fn :s3 -> config end)

      operation = %S3{body: UUIDv7.generate()}

      expect(ExAws.S3, :complete_multipart_upload, fn ^bucket_name, ^object_key, ^upload_id, ^parts ->
        operation
      end)

      expect(ExAws, :request, fn ^operation, opts ->
        assert opts.http_opts[:receive_timeout] == 60_000
        assert opts.http_opts[:pool_timeout] == 5_000
        assert Map.get(opts, :test) == :config
        {:ok, %{}}
      end)

      # When
      assert Storage.multipart_complete_upload(object_key, upload_id, parts, :test) == :ok

      # Then
      parts_count = length(parts)

      assert_received {^event_name, ^event_ref, %{duration: duration, parts_count: ^parts_count},
                       %{object_key: ^object_key, upload_id: ^upload_id}}

      assert is_number(duration)
    end

    test "returns a tagged error when the multipart upload no longer exists" do
      # Given
      bucket_name = UUIDv7.generate()
      upload_id = UUIDv7.generate()
      object_key = UUIDv7.generate()
      parts = [{1, "etag-1"}]
      config = %{test: :config}
      operation = %S3{body: UUIDv7.generate()}

      expect(Environment, :s3_bucket_name, fn -> bucket_name end)
      expect(ExAws.Config, :new, fn :s3 -> config end)

      expect(ExAws.S3, :complete_multipart_upload, fn ^bucket_name, ^object_key, ^upload_id, ^parts ->
        operation
      end)

      expect(ExAws, :request, fn ^operation, _opts ->
        {:error,
         {:http_error, 404,
          %{
            body: "<Error><Code>NoSuchUpload</Code><Message>The specified upload does not exist.</Message></Error>"
          }}}
      end)

      # When/Then
      assert Storage.multipart_complete_upload(object_key, upload_id, parts, :test) ==
               {:error, :multipart_upload_not_found}
    end

    test "returns the original error when a 404 response is not a missing multipart upload" do
      # Given
      bucket_name = UUIDv7.generate()
      upload_id = UUIDv7.generate()
      object_key = UUIDv7.generate()
      parts = [{1, "etag-1"}]
      config = %{test: :config}
      operation = %S3{body: UUIDv7.generate()}
      error = {:http_error, 404, %{body: "<Error><Code>NoSuchKey</Code></Error>"}}

      expect(Environment, :s3_bucket_name, fn -> bucket_name end)
      expect(ExAws.Config, :new, fn :s3 -> config end)

      expect(ExAws.S3, :complete_multipart_upload, fn ^bucket_name, ^object_key, ^upload_id, ^parts ->
        operation
      end)

      expect(ExAws, :request, fn ^operation, _opts ->
        {:error, error}
      end)

      # When/Then
      assert Storage.multipart_complete_upload(object_key, upload_id, parts, :test) == {:error, error}
    end
  end

  describe "generate_download_url/2" do
    test "generates the download URL using the ExAws.S3 module and sends the right telemetry event" do
      # Given
      event_name =
        Tuist.Telemetry.event_name_storage_generate_download_presigned_url()

      event_ref =
        :telemetry_test.attach_event_handlers(self(), [event_name])

      url = "https://tuist.io/download-url"
      object_key = UUIDv7.generate()
      bucket_name = UUIDv7.generate()
      expires_in = 60
      config = %{test: :config}

      expect(Environment, :s3_bucket_name, fn -> bucket_name end)
      expect(ExAws.Config, :new, fn :s3 -> config end)

      expect(ExAws.S3, :presigned_url, fn ^config,
                                          :get,
                                          ^bucket_name,
                                          ^object_key,
                                          [
                                            query_params: [],
                                            expires_in: ^expires_in
                                          ] ->
        {:ok, url}
      end)

      # When
      assert Storage.generate_download_url(object_key, :test, expires_in: expires_in) == url

      # Then
      assert_received {^event_name, ^event_ref, %{}, %{object_key: ^object_key}}
    end

    test "presigns with the configured addressing style" do
      object_key = "account/project/builds/hash/name"
      expect(Environment, :s3_bucket_name, 2, fn -> "tuist" end)
      expect(Environment, :s3_bucket_name, fn -> "cdn.example.com" end)

      base = %{
        access_key_id: "key",
        secret_access_key: "secret",
        region: "auto",
        scheme: "https://",
        host: "storage.example.com",
        port: 443
      }

      expect(ExAws.Config, :new, fn :s3 -> Map.put(base, :virtual_host, true) end)
      expect(ExAws.Config, :new, fn :s3 -> Map.put(base, :virtual_host, false) end)
      expect(ExAws.Config, :new, fn :s3 -> Map.merge(base, %{virtual_host: true, bucket_as_host: true}) end)

      virtual = URI.parse(Storage.generate_download_url(object_key, :test))
      path = URI.parse(Storage.generate_download_url(object_key, :test))
      bucket_host = URI.parse(Storage.generate_download_url(object_key, :test))

      assert {virtual.host, virtual.path} == {"tuist.storage.example.com", "/#{object_key}"}
      assert {path.host, path.path} == {"storage.example.com", "/tuist/#{object_key}"}
      assert {bucket_host.host, bucket_host.path} == {"cdn.example.com", "/#{object_key}"}
    end

    test "overrides the download filename" do
      url = "https://tuist.io/download-url"
      object_key = UUIDv7.generate()
      bucket_name = UUIDv7.generate()
      config = %{test: :config}
      content_disposition = ~s(attachment; filename="result_bundle.aar")

      expect(Environment, :s3_bucket_name, fn -> bucket_name end)
      expect(ExAws.Config, :new, fn :s3 -> config end)

      expect(ExAws.S3, :presigned_url, fn ^config,
                                          :get,
                                          ^bucket_name,
                                          ^object_key,
                                          [
                                            query_params: [
                                              {"response-content-disposition", ^content_disposition}
                                            ],
                                            expires_in: 3600
                                          ] ->
        {:ok, url}
      end)

      assert Storage.generate_download_url(object_key, :test, content_disposition: content_disposition) == url
    end
  end

  describe "generate_upload_url/2" do
    test "signs the requested headers into the URL so the object store verifies the upload" do
      url = "https://tuist.io/upload-url"
      object_key = UUIDv7.generate()
      bucket_name = UUIDv7.generate()
      expires_in = 60
      config = %{test: :config}
      signed_headers = [{"x-amz-checksum-sha256", "Zm9vYmFy"}]

      expect(Environment, :s3_bucket_name, fn -> bucket_name end)
      expect(ExAws.Config, :new, fn :s3 -> config end)

      expect(ExAws.S3, :presigned_url, fn ^config,
                                          :put,
                                          ^bucket_name,
                                          ^object_key,
                                          [
                                            query_params: [],
                                            expires_in: ^expires_in,
                                            headers: ^signed_headers
                                          ] ->
        {:ok, url}
      end)

      assert Storage.generate_upload_url(object_key, :test,
               expires_in: expires_in,
               signed_headers: signed_headers
             ) == url
    end

    test "generates the upload URL using the ExAws.S3 module and sends the right telemetry event" do
      # Given
      event_name =
        Tuist.Telemetry.event_name_storage_generate_upload_presigned_url()

      event_ref =
        :telemetry_test.attach_event_handlers(self(), [event_name])

      url = "https://tuist.io/upload-url"
      object_key = UUIDv7.generate()
      bucket_name = UUIDv7.generate()
      expires_in = 60
      config = %{test: :config}

      expect(Environment, :s3_bucket_name, fn -> bucket_name end)
      expect(ExAws.Config, :new, fn :s3 -> config end)

      expect(ExAws.S3, :presigned_url, fn ^config,
                                          :put,
                                          ^bucket_name,
                                          ^object_key,
                                          [
                                            query_params: [],
                                            expires_in: ^expires_in
                                          ] ->
        {:ok, url}
      end)

      # When
      assert Storage.generate_upload_url(object_key, :test, expires_in: expires_in) == url

      # Then
      assert_received {^event_name, ^event_ref, %{}, %{object_key: ^object_key}}
    end
  end

  describe "stream_object/2" do
    test "streams object" do
      # Given
      event_name =
        Tuist.Telemetry.event_name_storage_stream_object()

      event_ref =
        :telemetry_test.attach_event_handlers(self(), [event_name])

      bucket_name = UUIDv7.generate()
      object_key = UUIDv7.generate()
      url = "https://tuist.io/download-url"
      config = %{test: :config}

      expect(Environment, :s3_bucket_name, fn -> bucket_name end)
      expect(ExAws.Config, :new, fn :s3 -> config end)

      test_pid = self()

      expect(ExAws.S3, :download_file, fn ^bucket_name, ^object_key, :memory, opts ->
        send(test_pid, {:download_opts, opts})
        {:ok, url}
      end)

      stream = %Stream{}

      expect(ExAws, :stream!, fn _, %{test: :config, http_opts: http_opts} ->
        send(test_pid, {:http_opts, http_opts})
        stream
      end)

      # When
      got = Storage.stream_object(object_key, :test)

      # Then
      assert got == stream
      assert_received {^event_name, ^event_ref, %{}, %{object_key: ^object_key}}

      # A chunk that stalls has to time out and be retried within its task.
      assert_received {:download_opts, download_opts}
      assert_received {:http_opts, http_opts}
      assert Keyword.fetch!(download_opts, :timeout) >= 2 * Keyword.fetch!(http_opts, :receive_timeout)
    end
  end

  describe "download_to_file/3" do
    test "returns the downloaded file when the request succeeds" do
      # Given
      object_key = UUIDv7.generate()
      file_path = Path.join(System.tmp_dir!(), "#{UUIDv7.generate()}.zip")
      bucket_name = UUIDv7.generate()
      config = %{test: :config}

      expect(Environment, :s3_bucket_name, fn -> bucket_name end)
      expect(ExAws.Config, :new, fn :s3 -> config end)

      operation = %Download{bucket: bucket_name, path: object_key, dest: file_path}

      expect(ExAws.S3, :download_file, fn ^bucket_name, ^object_key, ^file_path, _opts -> operation end)
      expect(ExAws, :request, fn ^operation, _opts -> {:ok, :done} end)

      # When / Then
      assert {:ok, :done} = Storage.download_to_file(object_key, file_path, :test)
    end

    test "returns an error tuple instead of exiting when an S3 chunk download times out" do
      # Given
      object_key = UUIDv7.generate()
      file_path = Path.join(System.tmp_dir!(), "#{UUIDv7.generate()}.zip")
      bucket_name = UUIDv7.generate()
      config = %{test: :config}

      expect(Environment, :s3_bucket_name, fn -> bucket_name end)
      expect(ExAws.Config, :new, fn :s3 -> config end)

      operation = %Download{bucket: bucket_name, path: object_key, dest: file_path}

      expect(ExAws.S3, :download_file, fn ^bucket_name, ^object_key, ^file_path, _opts -> operation end)

      # ExAws downloads each chunk in a Task.async_stream whose per-chunk timeout
      # exits rather than raising, so a stalled chunk would otherwise escape as an
      # uncaught exit and crash the calling job (observed as an Oban.CrashError).
      expect(ExAws, :request, fn ^operation, _opts ->
        exit({:timeout, {Task.Supervised, :stream, [60_000]}})
      end)

      # When
      result = Storage.download_to_file(object_key, file_path, :test)

      # Then
      assert {:error, {:timeout, {Task.Supervised, :stream, [60_000]}}} = result
    end

    test "retries a chunk whose ranged GET stalls instead of failing the download" do
      # Given
      object_key = UUIDv7.generate()
      file_path = Path.join(System.tmp_dir!(), "#{UUIDv7.generate()}.zip")
      content = :crypto.strong_rand_bytes(1024)
      test_pid = self()
      {:ok, stalled} = Agent.start_link(fn -> false end)

      http_client = fn
        :head, _url, _body, _headers, _http_opts ->
          {:ok, %{status_code: 200, headers: [{"content-length", "#{byte_size(content)}"}], body: ""}}

        :get, _url, _body, _headers, http_opts ->
          send(test_pid, {:http_opts, http_opts})

          if Agent.get_and_update(stalled, &{&1, true}) do
            {:ok, %{status_code: 206, headers: [], body: content}}
          else
            {:error, %{reason: :timeout}}
          end
      end

      stub(Environment, :s3_bucket_name, fn -> "bucket" end)

      expect(ExAws.S3, :download_file, fn bucket, path, dest, opts ->
        send(test_pid, {:download_opts, opts})
        Mimic.call_original(ExAws.S3, :download_file, [bucket, path, dest, opts])
      end)

      stub(ExAws.Config, :new, fn :s3 ->
        Map.merge(Mimic.call_original(ExAws.Config, :new, [:s3]), %{
          http_client: __MODULE__.FakeHttpClient,
          retries: [max_attempts: 3, base_backoff_in_ms: 1, max_backoff_in_ms: 1]
        })
      end)

      :persistent_term.put(__MODULE__.FakeHttpClient, http_client)
      on_exit(fn -> :persistent_term.erase(__MODULE__.FakeHttpClient) end)

      # When
      result = Storage.download_to_file(object_key, file_path, :test)

      # Then
      assert {:ok, :done} = result
      assert File.read!(file_path) == content
      assert_received {:download_opts, download_opts}
      assert_received {:http_opts, http_opts}
      assert Keyword.fetch!(http_opts, :receive_timeout) < Keyword.fetch!(download_opts, :timeout)
      assert Keyword.fetch!(download_opts, :timeout) > to_timeout(minute: 1)
      File.rm(file_path)
    end

    test "returns :object_not_found when the object is missing" do
      # Given
      object_key = UUIDv7.generate()
      file_path = Path.join(System.tmp_dir!(), "#{UUIDv7.generate()}.zip")
      bucket_name = UUIDv7.generate()
      config = %{test: :config}

      expect(Environment, :s3_bucket_name, fn -> bucket_name end)
      expect(ExAws.Config, :new, fn :s3 -> config end)

      operation = %Download{bucket: bucket_name, path: object_key, dest: file_path}

      expect(ExAws.S3, :download_file, fn ^bucket_name, ^object_key, ^file_path, _opts -> operation end)

      # ExAws.S3.Download sizes the object with `head_object` through
      # `ExAws.request!` and rescues the raised error itself, so the status code
      # only survives in the inspected message.
      expect(ExAws, :request, fn ^operation, _opts ->
        {:error,
         %ExAws.Error{
           message:
             "ExAws Request Error!\n\n{:error, {:http_error, 404, %{body: \"\", headers: %{}, status_code: 404}}}\n"
         }}
      end)

      # When
      result = Storage.download_to_file(object_key, file_path, :test)

      # Then
      assert {:error, :object_not_found} = result
    end

    test "keeps non-404 ExAws errors as they are" do
      # Given
      object_key = UUIDv7.generate()
      file_path = Path.join(System.tmp_dir!(), "#{UUIDv7.generate()}.zip")
      bucket_name = UUIDv7.generate()
      config = %{test: :config}

      expect(Environment, :s3_bucket_name, fn -> bucket_name end)
      expect(ExAws.Config, :new, fn :s3 -> config end)

      operation = %Download{bucket: bucket_name, path: object_key, dest: file_path}

      expect(ExAws.S3, :download_file, fn ^bucket_name, ^object_key, ^file_path, _opts -> operation end)

      error = %ExAws.Error{
        message: "ExAws Request Error!\n\n{:error, {:http_error, 500, %{body: \"\", status_code: 500}}}\n"
      }

      expect(ExAws, :request, fn ^operation, _opts -> {:error, error} end)

      # When
      result = Storage.download_to_file(object_key, file_path, :test)

      # Then
      assert {:error, ^error} = result
    end
  end

  describe "object_exists?/1" do
    test "generates the download URL using the ExAws.S3 module and sends the right telemetry event" do
      # Given
      event_name =
        Tuist.Telemetry.event_name_storage_check_object_existence()

      event_ref =
        :telemetry_test.attach_event_handlers(self(), [event_name])

      object_key = UUIDv7.generate()
      bucket_name = UUIDv7.generate()
      config = %{test: :config}

      expect(Environment, :s3_bucket_name, fn -> bucket_name end)
      expect(ExAws.Config, :new, fn :s3 -> config end)

      operation = %S3{body: UUIDv7.generate()}

      expect(ExAws.S3, :head_object, fn ^bucket_name, ^object_key ->
        operation
      end)

      expect(ExAws, :request, fn ^operation, opts ->
        assert opts.http_opts[:receive_timeout] == 5_000
        assert opts.http_opts[:pool_timeout] == 5_000
        assert Map.get(opts, :test) == :config
        {:ok, %{}}
      end)

      # When
      assert Storage.object_exists?(object_key, :test) == true

      # Then
      assert_received {^event_name, ^event_ref, %{duration: duration}, %{object_key: ^object_key}}

      assert is_number(duration)
    end
  end

  describe "object_missing?/2" do
    test "is true only when the store answers 404, never when it fails or cannot be reached" do
      stub(Environment, :s3_bucket_name, fn -> "bucket" end)
      stub(ExAws.Config, :new, fn :s3 -> %{} end)
      stub(ExAws.S3, :head_object, fn "bucket", "key" -> %S3{} end)

      for {answer, missing} <- [
            {{:error, {:http_error, 404, %{}}}, true},
            {{:ok, %{}}, false},
            {{:error, {:http_error, 503, %{}}}, false},
            {{:error, :timeout}, false}
          ] do
        expect(ExAws, :request, fn _operation, _opts -> answer end)
        assert Storage.object_missing?("key", :test) == missing
      end
    end
  end

  describe "get_object_as_string/1" do
    test "obtains the object using ExAws.S3 and sends the right telemetry event" do
      # Given
      event_name =
        Tuist.Telemetry.event_name_storage_get_object_as_string()

      event_ref =
        :telemetry_test.attach_event_handlers(self(), [event_name])

      content = UUIDv7.generate()
      object_key = UUIDv7.generate()
      bucket_name = UUIDv7.generate()
      config = %{test: :config}

      expect(Environment, :s3_bucket_name, fn -> bucket_name end)
      expect(ExAws.Config, :new, fn :s3 -> config end)

      operation = %S3{body: UUIDv7.generate()}

      expect(ExAws.S3, :get_object, fn ^bucket_name, ^object_key ->
        operation
      end)

      expect(ExAws, :request, fn ^operation, opts ->
        assert opts.http_opts[:receive_timeout] == 30_000
        assert opts.http_opts[:pool_timeout] == 5_000
        assert Map.get(opts, :test) == :config
        {:ok, %{body: content}}
      end)

      # When
      assert Storage.get_object_as_string(object_key, :test) == content

      # Then
      assert_received {^event_name, ^event_ref, %{duration: duration}, %{object_key: ^object_key}}

      assert is_number(duration)
    end

    test "returns nil if the object doesn't exist" do
      # Given
      event_name =
        Tuist.Telemetry.event_name_storage_get_object_as_string()

      event_ref =
        :telemetry_test.attach_event_handlers(self(), [event_name])

      object_key = UUIDv7.generate()
      bucket_name = UUIDv7.generate()
      config = %{test: :config}

      expect(Environment, :s3_bucket_name, fn -> bucket_name end)
      expect(ExAws.Config, :new, fn :s3 -> config end)

      operation = %S3{body: UUIDv7.generate()}

      expect(ExAws.S3, :get_object, fn ^bucket_name, ^object_key ->
        operation
      end)

      expect(ExAws, :request, fn ^operation, opts ->
        assert opts.http_opts[:receive_timeout] == 30_000
        assert opts.http_opts[:pool_timeout] == 5_000
        assert Map.get(opts, :test) == :config
        {:error, {:http_error, 404, %{}}}
      end)

      # When
      assert Storage.get_object_as_string(object_key, :test) == nil

      # Then
      assert_received {^event_name, ^event_ref, %{duration: duration}, %{object_key: ^object_key}}

      assert is_number(duration)
    end
  end

  describe "get_object_range/3" do
    test "obtains only the requested object bytes" do
      event_name = Tuist.Telemetry.event_name_storage_get_object_range()
      event_ref = :telemetry_test.attach_event_handlers(self(), [event_name])
      object_key = UUIDv7.generate()
      bucket_name = UUIDv7.generate()
      config = %{test: :config}
      operation = %S3{body: UUIDv7.generate()}

      expect(Environment, :s3_bucket_name, fn -> bucket_name end)
      expect(ExAws.Config, :new, fn :s3 -> config end)
      expect(ExAws.S3, :get_object, fn ^bucket_name, ^object_key, [range: "bytes=0-1"] -> operation end)

      expect(ExAws, :request, fn ^operation, opts ->
        assert opts.http_opts == [receive_timeout: 30_000, pool_timeout: 5_000]
        {:ok, %{body: "pb"}}
      end)

      assert Storage.get_object_range(object_key, 0..1, :test) == {:ok, "pb"}

      assert_received {^event_name, ^event_ref, %{duration: duration}, %{object_key: ^object_key, range: 0..1}}

      assert is_number(duration)
    end
  end

  describe "multipart_abort/3" do
    test "aborts the upload in the bucket" do
      bucket_name = UUIDv7.generate()
      upload_id = UUIDv7.generate()
      object_key = UUIDv7.generate()
      operation = %S3{body: UUIDv7.generate()}

      expect(Environment, :s3_bucket_name, fn -> bucket_name end)
      expect(ExAws.Config, :new, fn :s3 -> %{test: :config} end)
      expect(ExAws.S3, :abort_multipart_upload, fn ^bucket_name, ^object_key, ^upload_id -> operation end)
      expect(ExAws, :request, fn ^operation, _opts -> {:ok, %{}} end)

      assert Storage.multipart_abort(object_key, upload_id, :test) == :ok
    end

    test "treats an upload that no longer exists as aborted" do
      stub(Environment, :s3_bucket_name, fn -> "bucket" end)
      stub(ExAws.Config, :new, fn :s3 -> %{} end)
      expect(ExAws, :request, fn _operation, _opts -> {:error, {:http_error, 404, %{body: "NoSuchUpload"}}} end)

      assert Storage.multipart_abort("key", "upload", :test) == :ok
    end

    test "returns other storage errors" do
      stub(Environment, :s3_bucket_name, fn -> "bucket" end)
      stub(ExAws.Config, :new, fn :s3 -> %{} end)
      expect(ExAws, :request, fn _operation, _opts -> {:error, {:http_error, 500, %{}}} end)

      assert Storage.multipart_abort("key", "upload", :test) == {:error, {:http_error, 500, %{}}}
    end

    test "is a no-op on Azure Blob, which discards uncommitted blocks itself" do
      stub(Environment, :object_storage_provider, fn -> :azure_blob end)
      reject(&ExAws.request/2)

      assert Storage.multipart_abort("key", "upload", :test) == :ok
    end
  end

  describe "multipart_start/1" do
    test "starts the multipart upload using ExAws.S3 and sends the right telemetry event" do
      # Given
      event_name =
        Tuist.Telemetry.event_name_storage_multipart_start_upload()

      event_ref =
        :telemetry_test.attach_event_handlers(self(), [event_name])

      upload_id = UUIDv7.generate()
      object_key = UUIDv7.generate()
      bucket_name = UUIDv7.generate()
      config = %{test: :config}

      expect(Environment, :s3_bucket_name, fn -> bucket_name end)
      expect(ExAws.Config, :new, fn :s3 -> config end)

      operation = %S3{body: UUIDv7.generate()}

      expect(ExAws.S3, :initiate_multipart_upload, fn ^bucket_name, ^object_key ->
        operation
      end)

      expect(ExAws, :request, fn ^operation, opts ->
        assert opts.http_opts[:receive_timeout] == 5_000
        assert opts.http_opts[:pool_timeout] == 5_000
        assert Map.get(opts, :test) == :config
        {:ok, %{body: %{upload_id: upload_id}}}
      end)

      # When
      assert Storage.multipart_start(object_key, :test) == {:ok, upload_id}

      # Then
      assert_received {^event_name, ^event_ref, %{duration: duration}, %{object_key: ^object_key}}

      assert is_number(duration)
    end

    test "returns an error and reports it when the object storage rejects the request" do
      # Given
      event_name = Tuist.Telemetry.event_name_storage_multipart_start_upload()
      event_ref = TelemetryCapture.attach_event_handlers([event_name])

      object_key = UUIDv7.generate()
      bucket_name = UUIDv7.generate()
      reason = {:http_error, 403, %{body: "<Code>InvalidAccessKeyId</Code>"}}

      expect(Environment, :s3_bucket_name, fn -> bucket_name end)
      expect(ExAws.Config, :new, fn :s3 -> %{test: :config} end)

      operation = %S3{headers: %{}}

      expect(ExAws.S3, :initiate_multipart_upload, fn ^bucket_name, ^object_key ->
        operation
      end)

      expect(ExAws, :request, fn ^operation, _opts -> {:error, reason} end)

      expect(Sentry, :capture_message, fn message, opts ->
        assert message == "Object storage rejected the start of a multipart upload"
        assert Keyword.get(opts, :level) == :error
        assert Keyword.get(opts, :extra)[:object_key] == object_key
        assert Keyword.get(opts, :extra)[:reason] =~ "InvalidAccessKeyId"
        :ok
      end)

      # When
      got = Storage.multipart_start(object_key, :test)

      # Then
      assert got == {:error, reason}
      refute_received {^event_name, ^event_ref, _measurements, _metadata}
    end
  end

  describe "deletion audit logging" do
    # The test environment runs Logger at :warning, which filters the audit
    # line before it reaches any handler, so the level is lowered around the
    # capture and restored afterwards. Safe here because this file is
    # `async: false`.
    defp capture_info_log(fun) do
      previous = Logger.level()
      Logger.configure(level: :info)

      try do
        ExUnit.CaptureLog.capture_log(fun)
      after
        Logger.configure(level: previous)
      end
    end

    test "records the account and prefix when a prefix is deleted" do
      # Given
      project_slug = UUIDv7.generate()
      account = %Account{name: "acme"}

      stub(Environment, :object_storage_provider, fn -> :azure_blob end)
      stub(AzureBlob, :list_objects, fn _, _ -> {:ok, %{body: %{contents: [], is_truncated: false}}} end)

      # When
      log =
        capture_info_log(fn ->
          Storage.delete_all_objects(project_slug, account)
        end)

      # Then
      assert log =~ "object storage deletion"
      assert log =~ "delete_all_objects"
      assert log =~ "acme"
      assert log =~ project_slug
    end

    test "records how many objects were deleted" do
      # Given
      account = %Account{name: "acme"}
      object_keys = [UUIDv7.generate(), UUIDv7.generate()]

      stub(Environment, :object_storage_provider, fn -> :azure_blob end)
      stub(AzureBlob, :delete_objects, fn ^object_keys, _opts -> :ok end)

      # When
      log =
        capture_info_log(fn ->
          Storage.delete_objects(object_keys, account)
        end)

      # Then
      assert log =~ "object storage deletion"
      assert log =~ "delete_objects"
      assert log =~ "storage_object_count=2"
    end

    test "records a failed deletion as a failure rather than staying silent" do
      # Given
      project_slug = UUIDv7.generate()
      account = %Account{name: "acme"}

      stub(Environment, :object_storage_provider, fn -> :azure_blob end)
      stub(AzureBlob, :list_objects, fn _, _ -> {:error, :list_failed} end)

      # When
      log =
        capture_info_log(fn ->
          Storage.delete_all_objects(project_slug, account)
        end)

      # Then
      assert log =~ "storage_outcome=failure"
    end
  end

  describe "delete_all_objects/2" do
    test "prefix deletion stops at the first failed page, including after an empty page" do
      stub(Environment, :object_storage_provider, fn -> :azure_blob end)

      for first <- [:empty, :ok, :failed], second <- [:ok, :failed] do
        stub(AzureBlob, :list_objects, fn _, opts ->
          case opts[:continuation_token] do
            nil ->
              contents = if first == :empty, do: [], else: [%{key: "plan/a"}]
              {:ok, %{body: %{contents: contents, is_truncated: true, next_continuation_token: "b"}}}

            "b" ->
              refute first == :failed
              {:ok, %{body: %{contents: [%{key: "plan/b"}], is_truncated: false}}}
          end
        end)

        stub(AzureBlob, :delete_objects, fn [key], _ ->
          send(self(), {:delete, key})
          result = if key == "plan/a", do: first, else: second
          if result == :failed, do: {:error, key}, else: :ok
        end)

        expected =
          cond do
            first == :failed -> {:error, "plan/a"}
            second == :failed -> {:error, "plan/b"}
            true -> :ok
          end

        assert Storage.delete_all_objects("plan/", :test) == expected
        if first != :empty, do: assert_received({:delete, "plan/a"})
        if first != :failed, do: assert_received({:delete, "plan/b"})
        refute_received {:delete, _}
      end
    end

    test "a partial S3 delete cannot complete a prefix" do
      stub(Environment, :s3_bucket_name, fn -> "bucket" end)
      page = %{contents: [%{key: "plan/a"}], is_truncated: false}
      error = %{key: "plan/a", code: "AccessDenied"}
      response = %{status_code: 200, body: %{errors: [error]}}

      stub(ExAws, :request, fn
        %S3{http_method: :get}, _ -> {:ok, %{body: page}}
        %S3{http_method: :post}, _ -> {:ok, response}
      end)

      assert {:error, {:delete_objects_failed, [^error]}} = Storage.delete_all_objects("plan/", :test)
    end

    test "returns Azure Blob deletion errors instead of hiding them" do
      # Given
      event_name =
        Tuist.Telemetry.event_name_storage_delete_all_objects()

      event_ref =
        :telemetry_test.attach_event_handlers(self(), [event_name])

      project_slug = UUIDv7.generate()

      expect(Environment, :object_storage_provider, fn -> :azure_blob end)

      expect(AzureBlob, :list_objects, fn _, opts ->
        assert opts[:prefix] == project_slug
        {:error, :list_failed}
      end)

      # When
      assert Storage.delete_all_objects(project_slug, :test) == {:error, :list_failed}

      # Then
      assert_received {^event_name, ^event_ref, %{duration: duration}, %{project_slug: ^project_slug}}

      assert is_number(duration)
    end

    test "deletes all objects using ExAws.S3 and sends the right telemetry event" do
      # Given
      event_name =
        Tuist.Telemetry.event_name_storage_delete_all_objects()

      event_ref =
        :telemetry_test.attach_event_handlers(self(), [event_name])

      project_slug = UUIDv7.generate()
      bucket_name = UUIDv7.generate()
      object_key = UUIDv7.generate()
      config = %{test: :config}

      stub(Environment, :s3_bucket_name, fn -> bucket_name end)
      stub(ExAws.Config, :new, fn :s3 -> config end)

      list_operation = %S3{body: UUIDv7.generate()}

      stub(ExAws.S3, :list_objects_v2, fn ^bucket_name, [prefix: ^project_slug, max_keys: _] ->
        list_operation
      end)

      expect(ExAws, :request, fn ^list_operation, %{test: :config} ->
        {:ok, %{body: %{contents: [%{key: object_key}], is_truncated: "false"}}}
      end)

      delete_operation = %S3{body: UUIDv7.generate()}

      expect(ExAws.S3, :delete_multiple_objects, fn ^bucket_name, [^object_key] ->
        delete_operation
      end)

      expect(ExAws, :request, fn ^delete_operation, %{test: :config} -> {:ok, %{status_code: 200}} end)

      # When
      assert Storage.delete_all_objects(project_slug, :test) == :ok

      # Then
      assert_received {^event_name, ^event_ref, %{duration: duration}, %{}}

      assert is_number(duration)
    end

    test "skips deletion if no objects with a given prefix exist" do
      # Given
      event_name =
        Tuist.Telemetry.event_name_storage_delete_all_objects()

      event_ref =
        :telemetry_test.attach_event_handlers(self(), [event_name])

      project_slug = UUIDv7.generate()
      bucket_name = UUIDv7.generate()
      config = %{test: :config}

      stub(Environment, :s3_bucket_name, fn -> bucket_name end)
      stub(ExAws.Config, :new, fn :s3 -> config end)

      list_operation = %S3{body: UUIDv7.generate()}

      stub(ExAws.S3, :list_objects_v2, fn ^bucket_name, [prefix: ^project_slug, max_keys: _] ->
        list_operation
      end)

      expect(ExAws, :request, fn ^list_operation, %{test: :config} ->
        {:ok, %{body: %{contents: [], is_truncated: false}}}
      end)

      # When
      assert Storage.delete_all_objects(project_slug, :test) == :ok

      # Then
      assert_received {^event_name, ^event_ref, %{duration: duration}, %{}}

      assert is_number(duration)
    end
  end

  describe "upload_file/4" do
    test "normalizes Azure Blob successful uploads to the shared success tuple" do
      # Given
      file_path = "/tmp/build.zip"
      object_key = UUIDv7.generate()

      expect(Environment, :object_storage_provider, fn -> :azure_blob end)

      expect(AzureBlob, :upload_file, fn ^file_path, ^object_key, [block_size: 10] ->
        :ok
      end)

      # When/Then
      assert Storage.upload_file(file_path, object_key, :test, block_size: 10) == {:ok, :done}
    end

    test "keeps Azure Blob upload errors unchanged" do
      # Given
      file_path = "/tmp/build.zip"
      object_key = UUIDv7.generate()

      expect(Environment, :object_storage_provider, fn -> :azure_blob end)

      expect(AzureBlob, :upload_file, fn ^file_path, ^object_key, [] ->
        {:error, :upload_failed}
      end)

      # When/Then
      assert Storage.upload_file(file_path, object_key, :test) == {:error, :upload_failed}
    end
  end

  describe "delete_object/2" do
    test "deletes one object using the bulk deletion API" do
      # Given
      object_key = UUIDv7.generate()
      bucket_name = UUIDv7.generate()
      config = %{test: :config}

      stub(Environment, :s3_bucket_name, fn -> bucket_name end)
      stub(ExAws.Config, :new, fn :s3 -> config end)

      delete_operation = %S3{body: UUIDv7.generate()}

      expect(ExAws.S3, :delete_multiple_objects, fn ^bucket_name, [^object_key] ->
        delete_operation
      end)

      expect(ExAws, :request, fn ^delete_operation, opts ->
        assert opts.http_opts[:receive_timeout] == 5_000
        assert opts.http_opts[:pool_timeout] == 5_000
        assert Map.get(opts, :test) == :config
        {:ok, %{status_code: 204}}
      end)

      # When/Then
      assert Storage.delete_object(object_key, :test) == :ok
    end

    test "passes custom timeout options to the bulk deletion API" do
      # Given
      object_key = UUIDv7.generate()
      bucket_name = UUIDv7.generate()
      config = %{test: :config}

      stub(Environment, :s3_bucket_name, fn -> bucket_name end)
      stub(ExAws.Config, :new, fn :s3 -> config end)

      delete_operation = %S3{body: UUIDv7.generate()}

      expect(ExAws.S3, :delete_multiple_objects, fn ^bucket_name, [^object_key] ->
        delete_operation
      end)

      expect(ExAws, :request, fn ^delete_operation, opts ->
        assert opts.http_opts[:receive_timeout] == 60_000
        assert opts.http_opts[:pool_timeout] == 2_000
        assert Map.get(opts, :test) == :config
        {:ok, %{status_code: 204}}
      end)

      # When/Then
      assert Storage.delete_objects([object_key], :test,
               receive_timeout: 60_000,
               pool_timeout: 2_000,
               task_timeout: 65_000
             ) == :ok
    end

    test "returns an error on unexpected S3 responses" do
      # Given
      object_key = UUIDv7.generate()
      bucket_name = UUIDv7.generate()
      config = %{test: :config}

      stub(Environment, :s3_bucket_name, fn -> bucket_name end)
      stub(ExAws.Config, :new, fn :s3 -> config end)

      delete_operation = %S3{body: UUIDv7.generate()}

      expect(ExAws.S3, :delete_multiple_objects, fn ^bucket_name, [^object_key] ->
        delete_operation
      end)

      expect(ExAws, :request, fn ^delete_operation, _opts ->
        {:ok, %{status_code: 500}}
      end)

      # When/Then
      assert {:error, {:unexpected_response, %{status_code: 500}}} = Storage.delete_object(object_key, :test)
    end

    test "returns an error when S3 reports per-object delete failures in a successful response" do
      # Given
      object_key = UUIDv7.generate()
      bucket_name = UUIDv7.generate()
      config = %{test: :config}

      stub(Environment, :s3_bucket_name, fn -> bucket_name end)
      stub(ExAws.Config, :new, fn :s3 -> config end)

      delete_operation = %S3{body: UUIDv7.generate()}

      expect(ExAws.S3, :delete_multiple_objects, fn ^bucket_name, [^object_key] ->
        delete_operation
      end)

      expect(ExAws, :request, fn ^delete_operation, _opts ->
        {:ok,
         %{
           status_code: 200,
           body: """
           <?xml version="1.0" encoding="UTF-8"?>
           <DeleteResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">
             <Deleted>
               <Key>deleted-object</Key>
             </Deleted>
             <Error>
               <Key>#{object_key}</Key>
               <Code>AccessDenied</Code>
               <Message>Access denied</Message>
             </Error>
           </DeleteResult>
           """
         }}
      end)

      # When
      assert {:error, {:delete_objects_failed, [error]}} = Storage.delete_object(object_key, :test)

      # Then
      assert error.key == object_key
      assert error.code == "AccessDenied"
      assert error.message == "Access denied"
    end

    test "returns an error when a successful S3 delete reply declares entities" do
      # Given
      object_key = UUIDv7.generate()
      bucket_name = UUIDv7.generate()

      stub(Environment, :s3_bucket_name, fn -> bucket_name end)
      stub(ExAws.Config, :new, fn :s3 -> %{} end)

      delete_operation = %S3{body: UUIDv7.generate()}

      expect(ExAws.S3, :delete_multiple_objects, fn ^bucket_name, [^object_key] ->
        delete_operation
      end)

      expect(ExAws, :request, fn ^delete_operation, _opts ->
        {:ok,
         %{
           status_code: 200,
           body: """
           <?xml version="1.0" encoding="UTF-8"?>
           <!DOCTYPE DeleteResult [<!ENTITY key "#{object_key}">]>
           <DeleteResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">
             <Error><Key>&key;</Key><Code>AccessDenied</Code></Error>
           </DeleteResult>
           """
         }}
      end)

      # When/Then
      assert {:error, {:unexpected_response, %{status_code: 200}}} = Storage.delete_object(object_key, :test)
    end

    test "deletes object chunks concurrently" do
      # Given
      bucket_name = UUIDv7.generate()
      config = %{test: :config}

      object_keys =
        Enum.map(1..1001, fn index ->
          "object-#{index}"
        end)

      first_chunk = Enum.take(object_keys, 1000)
      second_chunk = Enum.drop(object_keys, 1000)

      stub(Environment, :s3_bucket_name, fn -> bucket_name end)
      stub(ExAws.Config, :new, fn :s3 -> config end)

      first_operation = %S3{body: UUIDv7.generate()}
      second_operation = %S3{body: UUIDv7.generate()}

      expect(ExAws.S3, :delete_multiple_objects, 2, fn
        ^bucket_name, ^first_chunk -> first_operation
        ^bucket_name, ^second_chunk -> second_operation
      end)

      expect(ExAws, :request, 2, fn
        ^first_operation, _opts -> {:ok, %{status_code: 204}}
        ^second_operation, _opts -> {:ok, %{status_code: 204}}
      end)

      # When/Then
      assert Storage.delete_objects(object_keys, :test, max_concurrency: 2) == :ok
    end
  end

  describe "bucket helpers" do
    test "list_objects_from_bucket uses S3 by default" do
      bucket_name = UUIDv7.generate()
      operation = %S3{body: UUIDv7.generate()}

      expect(ExAws.S3, :list_objects_v2, fn ^bucket_name, [prefix: "prefix", max_keys: 10] ->
        operation
      end)

      expect(ExAws, :request, fn ^operation, config ->
        assert config.access_key_id == "test-access-key"
        assert config.http_opts == [receive_timeout: 30_000, pool_timeout: 5_000]
        {:ok, %{body: %{contents: []}}}
      end)

      assert Storage.list_objects_from_bucket(bucket_name, prefix: "prefix", max_keys: 10) ==
               {:ok, %{body: %{contents: []}}}
    end

    test "list_objects_from_bucket can opt into Azure Blob" do
      bucket_name = UUIDv7.generate()

      expect(AzureBlob, :list_objects, fn ^bucket_name, opts ->
        assert opts[:storage_provider] == :azure_blob
        {:ok, %{body: %{contents: []}}}
      end)

      assert Storage.list_objects_from_bucket(bucket_name, storage_provider: :azure_blob) ==
               {:ok, %{body: %{contents: []}}}
    end
  end

  describe "get_object_size/1" do
    test "gets the size using ExAws.S3 and sends the right telemetry event" do
      # Given
      event_name =
        Tuist.Telemetry.event_name_storage_get_object_as_string_size()

      event_ref =
        :telemetry_test.attach_event_handlers(self(), [event_name])

      size = 25
      object_key = UUIDv7.generate()
      bucket_name = UUIDv7.generate()
      config = %{test: :config}

      stub(Environment, :s3_bucket_name, fn -> bucket_name end)
      expect(ExAws.Config, :new, fn :s3 -> config end)

      operation = %S3{body: UUIDv7.generate()}

      expect(ExAws.S3, :head_object, fn ^bucket_name, ^object_key -> operation end)

      expect(ExAws, :request, fn ^operation, opts ->
        assert opts.http_opts[:receive_timeout] == 5_000
        assert opts.http_opts[:pool_timeout] == 5_000
        assert Map.get(opts, :test) == :config
        {:ok, %{headers: %{"content-length" => ["#{size}"]}}}
      end)

      # When
      assert {:ok, ^size} = Storage.get_object_size(object_key, :test)

      # Then
      assert_received {^event_name, ^event_ref, %{duration: duration, size: size}, %{object_key: ^object_key}}

      assert is_number(size)
      assert is_number(duration)
    end
  end

  describe "put_object/3" do
    test "puts object without region headers for non-account actors" do
      # Given
      object_key = UUIDv7.generate()
      content = "test content"
      bucket_name = UUIDv7.generate()
      config = %{test: :config}

      expect(Environment, :s3_bucket_name, fn -> bucket_name end)
      expect(ExAws.Config, :new, fn :s3 -> config end)

      operation = %S3{headers: %{}}

      expect(ExAws.S3, :put_object, fn ^bucket_name, ^object_key, ^content ->
        operation
      end)

      expect(ExAws, :request, fn ^operation, _opts ->
        # Verify no region headers are added
        assert operation.headers == %{}
        {:ok, %{status_code: 200}}
      end)

      # When
      Storage.put_object(object_key, content, :test)
    end

    test "puts object with X-Tigris-Regions header for account with usa region" do
      # Given
      account = %Account{region: :usa}
      object_key = UUIDv7.generate()
      content = "test content"
      bucket_name = UUIDv7.generate()
      config = %{test: :config}

      expect(Environment, :s3_bucket_name, fn -> bucket_name end)
      expect(ExAws.Config, :new, fn :s3 -> config end)

      operation = %S3{headers: %{}}

      expect(ExAws.S3, :put_object, fn ^bucket_name, ^object_key, ^content ->
        operation
      end)

      expect(ExAws, :request, fn updated_operation, _opts ->
        # Verify region header is added
        assert updated_operation.headers == %{"X-Tigris-Regions" => "usa"}
        {:ok, %{status_code: 200}}
      end)

      # When
      Storage.put_object(object_key, content, account)
    end

    test "puts object without region headers for account with all region" do
      # Given
      account = %Account{region: :all}
      object_key = UUIDv7.generate()
      content = "test content"
      bucket_name = UUIDv7.generate()
      config = %{test: :config}

      expect(Environment, :s3_bucket_name, fn -> bucket_name end)
      expect(ExAws.Config, :new, fn :s3 -> config end)

      operation = %S3{headers: %{}}

      expect(ExAws.S3, :put_object, fn ^bucket_name, ^object_key, ^content ->
        operation
      end)

      expect(ExAws, :request, fn ^operation, _opts ->
        # Verify no region headers are added
        assert operation.headers == %{}
        {:ok, %{status_code: 200}}
      end)

      # When
      Storage.put_object(object_key, content, account)
    end
  end

  describe "multipart_start/2 with region support" do
    test "starts multipart upload with X-Tigris-Regions header for account with europe region" do
      # Given
      account = %Account{region: :europe}
      event_name = Tuist.Telemetry.event_name_storage_multipart_start_upload()
      event_ref = :telemetry_test.attach_event_handlers(self(), [event_name])

      upload_id = UUIDv7.generate()
      object_key = UUIDv7.generate()
      bucket_name = UUIDv7.generate()
      config = %{test: :config}

      expect(Environment, :s3_bucket_name, fn -> bucket_name end)
      expect(ExAws.Config, :new, fn :s3 -> config end)

      operation = %S3{headers: %{}}

      expect(ExAws.S3, :initiate_multipart_upload, fn ^bucket_name, ^object_key ->
        operation
      end)

      expect(ExAws, :request, fn updated_operation, _opts ->
        # Verify region header is added
        assert updated_operation.headers == %{"X-Tigris-Regions" => "eur"}
        {:ok, %{body: %{upload_id: upload_id}}}
      end)

      # When
      assert Storage.multipart_start(object_key, account) == {:ok, upload_id}

      # Then
      assert_received {^event_name, ^event_ref, %{duration: duration}, %{object_key: ^object_key}}
      assert is_number(duration)
    end

    test "starts multipart upload with X-Tigris-Regions header for account with usa region" do
      # Given
      account = %Account{region: :usa}
      event_name = Tuist.Telemetry.event_name_storage_multipart_start_upload()
      event_ref = :telemetry_test.attach_event_handlers(self(), [event_name])

      upload_id = UUIDv7.generate()
      object_key = UUIDv7.generate()
      bucket_name = UUIDv7.generate()
      config = %{test: :config}

      expect(Environment, :s3_bucket_name, fn -> bucket_name end)
      expect(ExAws.Config, :new, fn :s3 -> config end)

      operation = %S3{headers: %{}}

      expect(ExAws.S3, :initiate_multipart_upload, fn ^bucket_name, ^object_key ->
        operation
      end)

      expect(ExAws, :request, fn updated_operation, _opts ->
        # Verify region header is added
        assert updated_operation.headers == %{"X-Tigris-Regions" => "usa"}
        {:ok, %{body: %{upload_id: upload_id}}}
      end)

      # When
      assert Storage.multipart_start(object_key, account) == {:ok, upload_id}

      # Then
      assert_received {^event_name, ^event_ref, %{duration: duration}, %{object_key: ^object_key}}
      assert is_number(duration)
    end

    test "starts multipart upload without region headers for account with all region" do
      # Given
      account = %Account{region: :all}
      event_name = Tuist.Telemetry.event_name_storage_multipart_start_upload()
      event_ref = :telemetry_test.attach_event_handlers(self(), [event_name])

      upload_id = UUIDv7.generate()
      object_key = UUIDv7.generate()
      bucket_name = UUIDv7.generate()
      config = %{test: :config}

      expect(Environment, :s3_bucket_name, fn -> bucket_name end)
      expect(ExAws.Config, :new, fn :s3 -> config end)

      operation = %S3{headers: %{}}

      expect(ExAws.S3, :initiate_multipart_upload, fn ^bucket_name, ^object_key ->
        operation
      end)

      expect(ExAws, :request, fn ^operation, _opts ->
        # Verify no region headers are added
        assert operation.headers == %{}
        {:ok, %{body: %{upload_id: upload_id}}}
      end)

      # When
      assert Storage.multipart_start(object_key, account) == {:ok, upload_id}

      # Then
      assert_received {^event_name, ^event_ref, %{duration: duration}, %{object_key: ^object_key}}
      assert is_number(duration)
    end
  end

  describe "custom S3 storage" do
    test "uses custom S3 config when account has custom storage configured" do
      # Given
      account = %Account{
        s3_bucket_name: "custom-bucket",
        s3_access_key_id: "CUSTOM_ACCESS_KEY",
        s3_secret_access_key: "CUSTOM_SECRET_KEY",
        s3_region: "eu-west-1"
      }

      url = "https://custom-bucket.s3.eu-west-1.amazonaws.com/test-key"
      object_key = UUIDv7.generate()

      expect(ExAws.S3, :presigned_url, fn config, :get, "custom-bucket", ^object_key, _opts ->
        assert config.access_key_id == "CUSTOM_ACCESS_KEY"
        assert config.secret_access_key == "CUSTOM_SECRET_KEY"
        assert config.region == "eu-west-1"
        {:ok, url}
      end)

      # When
      result = Storage.generate_download_url(object_key, account)

      # Then
      assert result == url
    end

    test "uses custom S3 config with custom endpoint" do
      # Given
      account = %Account{
        s3_bucket_name: "custom-bucket",
        s3_access_key_id: "CUSTOM_ACCESS_KEY",
        s3_secret_access_key: "CUSTOM_SECRET_KEY",
        s3_endpoint: "https://minio.example.com:9000"
      }

      url = "https://minio.example.com:9000/custom-bucket/test-key"
      object_key = UUIDv7.generate()

      expect(ExAws.S3, :presigned_url, fn config, :get, "custom-bucket", ^object_key, _opts ->
        assert config.access_key_id == "CUSTOM_ACCESS_KEY"
        assert config.secret_access_key == "CUSTOM_SECRET_KEY"
        assert config.region == "us-east-1"
        assert config.scheme == "https://"
        assert config.host == "minio.example.com"
        assert config.port == 9000
        {:ok, url}
      end)

      # When
      result = Storage.generate_download_url(object_key, account)

      # Then
      assert result == url
    end

    test "uses default region when custom storage has no region configured" do
      # Given
      account = %Account{
        s3_bucket_name: "custom-bucket",
        s3_access_key_id: "CUSTOM_ACCESS_KEY",
        s3_secret_access_key: "CUSTOM_SECRET_KEY",
        s3_region: nil
      }

      url = "https://custom-bucket.s3.amazonaws.com/test-key"
      object_key = UUIDv7.generate()

      expect(ExAws.S3, :presigned_url, fn config, :get, "custom-bucket", ^object_key, _opts ->
        assert config.region == "us-east-1"
        {:ok, url}
      end)

      # When
      result = Storage.generate_download_url(object_key, account)

      # Then
      assert result == url
    end

    test "does not use custom storage when only bucket_name is set" do
      # Given
      account = %Account{
        s3_bucket_name: "custom-bucket",
        s3_access_key_id: nil,
        s3_secret_access_key: nil
      }

      url = "https://default-bucket.s3.amazonaws.com/test-key"
      object_key = UUIDv7.generate()
      bucket_name = UUIDv7.generate()
      config = %{test: :config}

      expect(Environment, :s3_bucket_name, fn -> bucket_name end)
      expect(ExAws.Config, :new, fn :s3 -> config end)

      expect(ExAws.S3, :presigned_url, fn ^config, :get, ^bucket_name, ^object_key, _opts ->
        {:ok, url}
      end)

      # When
      result = Storage.generate_download_url(object_key, account)

      # Then
      assert result == url
    end

    test "does not add Tigris region headers for custom S3 storage" do
      # Given
      account = %Account{
        s3_bucket_name: "custom-bucket",
        s3_access_key_id: "CUSTOM_ACCESS_KEY",
        s3_secret_access_key: "CUSTOM_SECRET_KEY",
        region: :europe
      }

      object_key = UUIDv7.generate()
      content = "test content"

      operation = %S3{headers: %{}}

      expect(ExAws.S3, :put_object, fn "custom-bucket", ^object_key, ^content ->
        operation
      end)

      expect(ExAws, :request, fn updated_operation, _opts ->
        assert updated_operation.headers == %{}
        {:ok, %{status_code: 200}}
      end)

      # When
      Storage.put_object(object_key, content, account)
    end

    test "multipart_start does not add Tigris headers for custom S3 storage" do
      # Given
      account = %Account{
        s3_bucket_name: "custom-bucket",
        s3_access_key_id: "CUSTOM_ACCESS_KEY",
        s3_secret_access_key: "CUSTOM_SECRET_KEY",
        region: :usa
      }

      upload_id = UUIDv7.generate()
      object_key = UUIDv7.generate()

      operation = %S3{headers: %{}}

      expect(ExAws.S3, :initiate_multipart_upload, fn "custom-bucket", ^object_key ->
        operation
      end)

      expect(ExAws, :request, fn updated_operation, _opts ->
        assert updated_operation.headers == %{}
        {:ok, %{body: %{upload_id: upload_id}}}
      end)

      # When
      result = Storage.multipart_start(object_key, account)

      # Then
      assert result == {:ok, upload_id}
    end

    test "object_exists? uses custom S3 config" do
      # Given
      account = %Account{
        s3_bucket_name: "custom-bucket",
        s3_access_key_id: "CUSTOM_ACCESS_KEY",
        s3_secret_access_key: "CUSTOM_SECRET_KEY",
        s3_region: "ap-southeast-1"
      }

      object_key = UUIDv7.generate()
      operation = %S3{body: UUIDv7.generate()}

      expect(ExAws.S3, :head_object, fn "custom-bucket", ^object_key ->
        operation
      end)

      expect(ExAws, :request, fn ^operation, config ->
        assert config.access_key_id == "CUSTOM_ACCESS_KEY"
        assert config.secret_access_key == "CUSTOM_SECRET_KEY"
        assert config.region == "ap-southeast-1"
        {:ok, %{}}
      end)

      # When
      result = Storage.object_exists?(object_key, account)

      # Then
      assert result == true
    end

    test "delete_all_objects uses custom S3 config" do
      # Given
      account = %Account{
        s3_bucket_name: "custom-bucket",
        s3_access_key_id: "CUSTOM_ACCESS_KEY",
        s3_secret_access_key: "CUSTOM_SECRET_KEY"
      }

      prefix = UUIDv7.generate()
      object_key = UUIDv7.generate()
      list_operation = %S3{body: UUIDv7.generate()}

      stub(ExAws.S3, :list_objects_v2, fn "custom-bucket", [prefix: ^prefix, max_keys: _] ->
        list_operation
      end)

      expect(ExAws, :request, fn ^list_operation, config ->
        assert config.access_key_id == "CUSTOM_ACCESS_KEY"
        {:ok, %{body: %{contents: [%{key: object_key}], is_truncated: false}}}
      end)

      delete_operation = %S3{body: UUIDv7.generate()}

      expect(ExAws.S3, :delete_multiple_objects, fn "custom-bucket", [^object_key] ->
        delete_operation
      end)

      expect(ExAws, :request, fn ^delete_operation, config ->
        assert config.access_key_id == "CUSTOM_ACCESS_KEY"
        {:ok, %{status_code: 200}}
      end)

      # When
      result = Storage.delete_all_objects(prefix, account)

      # Then
      assert result == :ok
    end

    test "custom S3 storage takes precedence over default Tigris storage" do
      # Given
      account = %Account{
        s3_bucket_name: "custom-bucket",
        s3_access_key_id: "CUSTOM_ACCESS_KEY",
        s3_secret_access_key: "CUSTOM_SECRET_KEY"
      }

      url = "https://custom-bucket.s3.amazonaws.com/test-key"
      object_key = UUIDv7.generate()

      expect(ExAws.S3, :presigned_url, fn config, :get, "custom-bucket", ^object_key, _opts ->
        assert config.access_key_id == "CUSTOM_ACCESS_KEY"
        {:ok, url}
      end)

      # When
      result = Storage.generate_download_url(object_key, account)

      # Then
      assert result == url
    end
  end

  describe "azure blob provider" do
    test "delegates generated download URLs to Azure Blob when configured as the default provider" do
      object_key = UUIDv7.generate()
      url = "https://tuiststorage.blob.core.windows.net/tuist/#{object_key}?sig=signature"

      expect(Environment, :object_storage_provider, fn -> :azure_blob end)
      expect(AzureBlob, :generate_download_url, fn ^object_key, _opts -> url end)

      assert Storage.generate_download_url(object_key, :test) == url
    end

    test "custom S3 storage takes precedence over the Azure Blob default provider" do
      account = %Account{
        s3_bucket_name: "custom-bucket",
        s3_access_key_id: "CUSTOM_ACCESS_KEY",
        s3_secret_access_key: "CUSTOM_SECRET_KEY"
      }

      object_key = UUIDv7.generate()
      url = "https://custom-bucket.s3.amazonaws.com/test-key"

      expect(ExAws.S3, :presigned_url, fn config, :get, "custom-bucket", ^object_key, _opts ->
        assert config.access_key_id == "CUSTOM_ACCESS_KEY"
        {:ok, url}
      end)

      assert Storage.generate_download_url(object_key, account) == url
    end
  end

  describe "HTTP client options" do
    setup do
      test_pid = self()

      :persistent_term.put(__MODULE__.FakeHttpClient, fn method, _url, _body, _headers, http_opts ->
        send(test_pid, {:http_request, method, http_opts})
        {:ok, %{status_code: 200, headers: [{"content-length", "2"}], body: "ok"}}
      end)

      on_exit(fn -> :persistent_term.erase(__MODULE__.FakeHttpClient) end)

      stub(Environment, :s3_bucket_name, fn -> "bucket" end)
      stub(Environment, :object_storage_provider, fn -> :s3 end)
      :ok
    end

    test "metadata requests reach the HTTP client with the short timeouts" do
      # Given
      stub_s3_config(%{})

      # When
      assert Storage.object_exists?("key", :test)

      # Then
      assert_received {:http_request, :head, http_opts}
      assert http_opts == [receive_timeout: 5_000, pool_timeout: 5_000]
    end

    test "object transfers reach the HTTP client with the longer receive timeout" do
      # Given
      stub_s3_config(%{})

      # When
      assert Storage.get_object("key", :test) == {:ok, "ok"}

      # Then
      assert_received {:http_request, :get, http_opts}
      assert http_opts == [receive_timeout: 30_000, pool_timeout: 5_000]
    end

    test "streamed uploads reach the HTTP client through the transfer pool" do
      # Given
      stub_s3_config(%{})
      test_pid = self()

      :persistent_term.put(__MODULE__.FakeHttpClient, fn method, url, _body, _headers, http_opts ->
        send(test_pid, {:http_request, method, http_opts})

        cond do
          method == :put ->
            {:ok, %{status_code: 200, headers: [{"etag", ~s("part")}], body: ""}}

          String.contains?(url, "uploadId=") ->
            {:ok,
             %{
               status_code: 200,
               headers: [],
               body: "<CompleteMultipartUploadResult><ETag>e</ETag></CompleteMultipartUploadResult>"
             }}

          true ->
            {:ok,
             %{
               status_code: 200,
               headers: [],
               body: "<InitiateMultipartUploadResult><UploadId>u</UploadId></InitiateMultipartUploadResult>"
             }}
        end
      end)

      expect(ExAws.S3, :upload, fn source, bucket, key, opts ->
        send(test_pid, {:upload_opts, opts})
        Mimic.call_original(ExAws.S3, :upload, [source, bucket, key, opts])
      end)

      # When
      Storage.upload([String.duplicate("a", 5 * 1024 * 1024)], "key", :test)

      # Then
      for expected_method <- [:post, :put, :post] do
        assert_received {:http_request, ^expected_method, http_opts}
        assert Keyword.fetch!(http_opts, :finch) == Tuist.TransferFinch
      end

      # A part that stalls for the whole receive timeout is retried within its task.
      assert_received {:upload_opts, upload_opts}
      assert Keyword.fetch!(upload_opts, :timeout) >= 2 * Environment.s3_receive_timeout(%{})
    end

    test "keeps HTTP options already present in the ExAws config" do
      # Given
      stub_s3_config(%{http_opts: [receive_timeout: 1, pool_max_idle_time: 10_000]})

      # When
      assert Storage.object_exists?("key", :test)

      # Then
      assert_received {:http_request, :head, http_opts}
      assert Keyword.fetch!(http_opts, :pool_max_idle_time) == 10_000
      assert Keyword.fetch!(http_opts, :receive_timeout) == 5_000
      assert Keyword.fetch!(http_opts, :pool_timeout) == 5_000
    end
  end

  defp stub_s3_config(extra) do
    stub(ExAws.Config, :new, fn :s3 ->
      ExAws.Config
      |> Mimic.call_original(:new, [:s3])
      |> Map.merge(%{http_client: __MODULE__.FakeHttpClient, retries: [max_attempts: 1]})
      |> Map.merge(extra)
    end)
  end

  defmodule FakeHttpClient do
    @moduledoc false
    @behaviour ExAws.Request.HttpClient

    @impl true
    def request(method, url, body, headers, http_opts) do
      :persistent_term.get(__MODULE__).(method, url, body, headers, http_opts)
    end
  end
end
