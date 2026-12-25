defmodule TuistWeb.PreviewController do
  use TuistWeb, :controller

  alias Tuist.AppBuilds
  alias Tuist.Authorization
  alias Tuist.Storage
  alias TuistWeb.Authentication
  alias TuistWeb.Errors.NotFoundError
  alias TuistWeb.Plugs.LoaderPlug

  plug LoaderPlug

  plug :assign_current_preview
       when action in [
              :download_qr_code_svg,
              :download_icon,
              :download_preview,
              :download_archive,
              :download_apk,
              :manifest
            ]

  plug :authorize_preview_download when action in [:download_preview, :download_archive, :download_apk, :manifest]
  plug :authorize_preview_icon when action in [:download_icon]

  def latest_badge(conn, _params) do
    conn
    |> redirect(to: ~p"/app/images/previews-badge.svg")
    |> halt()
  end

  def latest(
        %{assigns: %{selected_project: project}} = conn,
        %{"account_handle" => account_handle, "project_handle" => project_handle} = params
      ) do
    bundle_id = params["bundle-id"]

    remote_builds =
      Authorization.authorize(:remote_build_preview_read, Authentication.current_user(conn), project) == :ok

    latest_previews = AppBuilds.latest_previews_with_distinct_bundle_ids(project, remote_builds: remote_builds)

    latest_preview =
      if is_nil(bundle_id) do
        List.first(latest_previews)
      else
        Enum.find(latest_previews, fn preview -> preview.bundle_identifier == bundle_id end)
      end

    latest_preview = latest_preview && %{latest_preview | project: project}

    if latest_preview && can_read_preview?(conn, latest_preview) do
      conn
      |> redirect(to: ~p"/#{account_handle}/#{project_handle}/previews/#{latest_preview.id}")
      |> halt()
    else
      deny_preview_access(conn)
    end
  end

  def download_qr_code_svg(
        conn,
        %{"account_handle" => account_handle, "project_handle" => project_handle, "id" => preview_id} = _params
      ) do
    {:ok, qr_code_image} =
      ~p"/#{account_handle}/#{project_handle}/previews/#{preview_id}"
      |> url()
      |> QRCode.create(:low)
      |> QRCode.render()

    conn
    |> put_resp_content_type("image/svg+xml")
    |> send_resp(200, qr_code_image)
  end

  def download_qr_code_png(
        conn,
        %{"account_handle" => account_handle, "project_handle" => project_handle, "id" => preview_id} = _params
      ) do
    {:ok, qr_code_image} =
      ~p"/#{account_handle}/#{project_handle}/previews/#{preview_id}"
      |> url()
      |> QRCode.create(:low)
      |> QRCode.render(:png)

    conn
    |> put_resp_content_type("image/png", nil)
    |> send_resp(200, qr_code_image)
  end

  def download_icon(
        %{assigns: %{selected_account: account}} = conn,
        %{"account_handle" => account_handle, "project_handle" => project_handle, "id" => preview_id} = _params
      ) do
    object_key =
      AppBuilds.icon_storage_key(%{
        account_handle: account_handle,
        project_handle: project_handle,
        preview_id: preview_id
      })

    if Storage.object_exists?(object_key, account) do
      conn
      |> put_resp_content_type("image/png", nil)
      |> send_chunked(:ok)
      |> stream_object(object_key, account)
    else
      send_resp(conn, 404, "")
    end
  end

  defp stream_object(conn, object_key, account) do
    object_key
    |> Storage.stream_object(account)
    |> Enum.reduce_while(conn, fn chunk, conn ->
      case chunk(conn, chunk) do
        {:ok, conn} -> {:cont, conn}
        {:error, _reason} -> {:halt, conn}
      end
    end)
  end

  # iOS extracts the software-package URL from the manifest and retries that
  # exact URL on queued/stuck installs without re-fetching the manifest, so the
  # presigned url baked into the manifest gets a generous window. A browser
  # hitting /app.ipa directly re-mints the url on every request, so that path
  # keeps the shorter default.
  @manifest_ipa_url_expires_in 24 * 60 * 60
  @archive_ipa_url_expires_in 60 * 60

  def download_archive(
        %{assigns: %{current_preview: preview, selected_account: account}} = conn,
        %{"account_handle" => account_handle, "project_handle" => project_handle} = _params
      ) do
    url = ipa_download_url(preview, account_handle, project_handle, account, @archive_ipa_url_expires_in)

    conn
    |> redirect(external: url)
    |> halt()
  end

  defp ipa_download_url(preview, account_handle, project_handle, account, expires_in) do
    app_build = AppBuilds.latest_ipa_app_build_for_preview(preview)

    storage_key =
      app_build &&
        AppBuilds.storage_key(%{
          account_handle: account_handle,
          project_handle: project_handle,
          app_build: app_build
        })

    if is_nil(app_build) or not Storage.object_exists?(storage_key, account) do
      raise NotFoundError, dgettext("dashboard", "The preview ipa doesn't exist or has expired.")
    end

    Storage.generate_download_url(storage_key, account, expires_in: expires_in)
  end

  def download_apk(
        %{assigns: %{current_preview: preview, selected_account: account}} = conn,
        %{"account_handle" => account_handle, "project_handle" => project_handle} = _params
      ) do
    app_build = AppBuilds.latest_apk_app_build_for_preview(preview)

    storage_key =
      app_build &&
        AppBuilds.storage_key(%{
          account_handle: account_handle,
          project_handle: project_handle,
          app_build: app_build
        })

    if is_nil(app_build) or not Storage.object_exists?(storage_key, account) do
      raise NotFoundError, dgettext("dashboard", "The preview APK doesn't exist or has expired.")
    end

    content_disposition = if app_build.artifact_storage_key, do: ~s(attachment; filename="app.apk")

    url =
      Storage.generate_download_url(storage_key, account,
        expires_in: 3600,
        content_disposition: content_disposition
      )

    conn
    |> redirect(external: url)
    |> halt()
  end

  def manifest(
        %{assigns: %{current_preview: preview, selected_account: account}} = conn,
        %{"account_handle" => account_handle, "project_handle" => project_handle} = _params
      ) do
    # The manifest points the software-package asset directly at a presigned
    # storage URL. iOS' install daemon does not follow redirects for this URL,
    # so it must resolve to the ipa without any indirection through the server.
    ipa_url =
      preview
      |> ipa_download_url(account_handle, project_handle, account, @manifest_ipa_url_expires_in)
      |> Plug.HTML.html_escape()

    # Uploaders choose these freely, and the manifest is served from the
    # dashboard origin, so unescaped markup would run as script there.
    bundle_identifier = Plug.HTML.html_escape(preview.bundle_identifier || "")
    version = Plug.HTML.html_escape(preview.version || "")

    plist_content = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
        <dict>
            <key>items</key>
            <array>
                <dict>
                    <key>assets</key>
                    <array>
                        <dict>
                            <key>kind</key>
                            <string>software-package</string>
                            <key>url</key>
                            <string>#{ipa_url}</string>
                          </dict>
                    </array>
                    <key>metadata</key>
                    <dict>
                        <key>bundle-identifier</key>
                        <string>#{bundle_identifier}</string>
                        <key>bundle-version</key>
                        <string>#{version}</string>
                        <key>kind</key>
                        <string>software</string>
                        <key>title</key>
                        <string>App</string>
                    </dict>

                </dict>
            </array>
        </dict>
    </plist>
    """

    # Only iOS' installer reads the manifest; a browser opening it must not
    # run anything or load subresources.
    conn
    |> put_resp_header("content-security-policy", "default-src 'none'; sandbox")
    |> put_resp_content_type("application/xml")
    |> send_resp(200, plist_content)
  end

  def download_preview(
        %{assigns: %{current_preview: preview, selected_account: account}} = conn,
        %{"account_handle" => account_handle, "project_handle" => project_handle} = _params
      ) do
    app_builds = preview.app_builds

    case ensure_preview_objects_exist(app_builds, account_handle, project_handle, account) do
      :ok ->
        conn =
          conn
          |> put_resp_content_type("application/zip")
          |> put_resp_header(
            "content-disposition",
            "attachment; filename=\"preview-#{preview.id}.zip\""
          )
          |> send_chunked(200)

        zip_stream =
          app_builds
          |> Enum.map(fn app_build ->
            storage_key =
              AppBuilds.storage_key(%{
                account_handle: account_handle,
                project_handle: project_handle,
                app_build: app_build
              })

            content_stream = Storage.stream_object(storage_key, account)
            extension = if app_build.type == :apk, do: "apk", else: "zip"
            filename = "#{app_build.id}.#{extension}"

            Zstream.entry(filename, content_stream)
          end)
          |> Zstream.zip()

        Enum.reduce_while(zip_stream, conn, fn chunk, conn ->
          case chunk(conn, chunk) do
            {:ok, conn} -> {:cont, conn}
            {:error, _reason} -> {:halt, conn}
          end
        end)

      {:error, :missing_object} ->
        raise NotFoundError, "The preview download doesn't exist or has expired."
    end
  end

  defp ensure_preview_objects_exist(app_builds, account_handle, project_handle, account) do
    all_exist? =
      Enum.all?(app_builds, fn app_build ->
        storage_key =
          AppBuilds.storage_key(%{
            account_handle: account_handle,
            project_handle: project_handle,
            app_build: app_build
          })

        Storage.object_exists?(storage_key, account)
      end)

    if all_exist? do
      :ok
    else
      {:error, :missing_object}
    end
  end

  defp authorize_preview_download(%{assigns: %{current_preview: preview}} = conn, _opts) do
    if AppBuilds.verify_preview_install_token(preview, conn.query_params["token"]) == :ok or
         can_read_preview?(conn, preview) do
      conn
    else
      deny_preview_access(conn)
    end
  end

  defp authorize_preview_icon(%{assigns: %{current_preview: preview}} = conn, _opts) do
    if AppBuilds.verify_preview_icon_token(preview, conn.query_params["token"]) == :ok or
         can_read_preview?(conn, preview) do
      conn
    else
      deny_preview_access(conn)
    end
  end

  defp can_read_preview?(conn, preview) do
    AppBuilds.public_preview?(preview) or
      AppBuilds.authorize_preview_read(Authentication.current_user(conn), preview, preview.project) == :ok
  end

  defp deny_preview_access(conn) do
    if Authentication.authenticated?(conn) do
      raise NotFoundError, "The page you are looking for doesn't exist or has been moved."
    else
      conn
      |> Authentication.require_authenticated_user([])
      |> halt()
    end
  end

  defp assign_current_preview(%{params: %{"id" => preview_id}, assigns: %{selected_project: project}} = conn, _opts) do
    case AppBuilds.preview_by_id(preview_id, project_id: project.id, preload: [:app_builds, :project]) do
      {:error, :not_found} ->
        raise NotFoundError, "Preview not found."

      {:ok, preview} ->
        assign(conn, :current_preview, preview)

      {:error, _} ->
        raise NotFoundError,
              "Preview not found."
    end
  end
end
