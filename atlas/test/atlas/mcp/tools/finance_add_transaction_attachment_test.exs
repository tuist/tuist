defmodule Atlas.MCP.Tools.FinanceAddTransactionAttachmentTest do
  use Atlas.MCP.ToolCase
  use Mimic

  alias Atlas.Documents.Document
  alias Atlas.Documents.Storage
  alias Atlas.Finance.Config
  alias Atlas.Finance.Providers.Qonto
  alias Atlas.MCP.Tools.FinanceAddTransactionAttachment

  test "passes the configured source map to the provider" do
    source = %{key: "qonto-main", provider: :qonto, name: "Qonto Main"}
    document = insert_document!()
    assert {:ok, _result} = Storage.put_object(document.storage_key, "receipt contents")

    expect(Config, :fetch_source, fn "qonto-main" -> {:ok, source} end)

    expect(Qonto, :add_attachment, fn ^source, "transaction-1", "receipt contents", "receipt.pdf", "application/pdf" ->
      {:ok, %{"id" => "attachment-1"}}
    end)

    assert {:ok, result} =
             execute_tool(FinanceAddTransactionAttachment, executive_mcp_conn(), %{
               "source_key" => "qonto-main",
               "transaction_external_id" => "transaction-1",
               "document_id" => document.id
             })

    assert result.success
    assert result.attachment_id == "attachment-1"
    assert result.filename == "receipt.pdf"
  end

  test "uploads to a Mercury transaction with the write token" do
    source = %{key: "mercury", provider: :mercury, name: "Mercury", api_token: "read", write_api_token: "write"}
    document = insert_document!()
    assert {:ok, _result} = Storage.put_object(document.storage_key, "resolution contents")

    expect(Config, :fetch_source, fn "mercury" -> {:ok, source} end)

    expect(Req, :request, fn %Req.Request{} = request ->
      assert request.method == :post

      assert URI.to_string(request.url) ==
               "https://api.mercury.com/api/v1/transaction/3fa85f64-5717-4562-b3fc-2c963f66afa6/attachments"

      assert request.options.auth == {:bearer, "write"}

      assert request.options.form_multipart == [
               attachmentType: "other",
               file: {"resolution contents", filename: "receipt.pdf", content_type: "application/pdf"}
             ]

      {:ok, %Req.Response{status: 200, body: %{"attachmentId" => "att-1", "downloadUrl" => "https://example.com"}}}
    end)

    assert {:ok, result} =
             execute_tool(FinanceAddTransactionAttachment, executive_mcp_conn(), %{
               "source_key" => "mercury",
               "transaction_external_id" => "3fa85f64-5717-4562-b3fc-2c963f66afa6",
               "document_id" => document.id
             })

    assert result.attachment_id == "att-1"
  end

  test "refuses a Mercury transaction ID that names another endpoint" do
    source = %{key: "mercury", provider: :mercury, name: "Mercury", api_token: "read", write_api_token: "write"}
    document = insert_document!()
    assert {:ok, _result} = Storage.put_object(document.storage_key, "resolution contents")

    stub(Config, :fetch_source, fn "mercury" -> {:ok, source} end)
    reject(&Req.request/1)

    assert {:error, message} =
             execute_tool(FinanceAddTransactionAttachment, executive_mcp_conn(), %{
               "source_key" => "mercury",
               "transaction_external_id" => "../account/3fa85f64-5717-4562-b3fc-2c963f66afa6/request-send-money?x=",
               "document_id" => document.id
             })

    assert message =~ "transaction_external_id must be a Mercury transaction ID"
  end

  defp insert_document! do
    storage_key = "documents/#{System.unique_integer([:positive])}/receipt.pdf"

    %Document{}
    |> Document.changeset(%{
      title: "Receipt",
      original_filename: "receipt.pdf",
      content_type: "application/pdf",
      byte_size: 16,
      checksum_sha256: "checksum-#{System.unique_integer([:positive])}",
      storage_bucket: "test-documents",
      storage_key: storage_key,
      source: "upload",
      status: "ready"
    })
    |> Repo.insert!()
  end
end
