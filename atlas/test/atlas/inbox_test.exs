defmodule Atlas.InboxTest do
  use Atlas.DataCase, async: true
  use Mimic
  use Oban.Testing, repo: Atlas.Repo

  alias Atlas.Accounts.Account
  alias Atlas.Accounts.Agents.EmailEventAgent
  alias Atlas.Accounts.Contact
  alias Atlas.Accounts.Event
  alias Atlas.Agents.Sessions
  alias Atlas.Documents
  alias Atlas.Documents.Document
  alias Atlas.Documents.Workers.ProcessDocument
  alias Atlas.Inbox
  alias Atlas.Inbox.Dkim
  alias Atlas.Inbox.EmailParser
  alias Atlas.Inbox.InboxEmail
  alias Atlas.Inbox.Workers.IngestEmail
  alias Atlas.LLMs.Runner
  alias Atlas.Repo
  alias Atlas.Users.User

  describe "verify_signature/4" do
    test "accepts a timestamp-prefixed HMAC signature" do
      body = "Subject: Hello\n\nBody"
      timestamp = "1778160000"
      signature = sign(body, timestamp, "secret")

      assert :ok = Inbox.verify_signature(body, timestamp, signature, "secret")
    end

    test "rejects an invalid signature" do
      body = "Subject: Hello\n\nBody"
      timestamp = "1778160000"

      assert {:error, :invalid_signature} =
               Inbox.verify_signature(body, timestamp, sign(body, timestamp, "other"), "secret")
    end
  end

  describe "domains_aligned?/2" do
    test "aligns an exact domain match" do
      assert Inbox.domains_aligned?("tuist.dev", "tuist.dev")
    end

    test "a parent-domain key aligns with a subdomain sender" do
      assert Inbox.domains_aligned?("eng.tuist.dev", "tuist.dev")
    end

    test "a subdomain key does NOT align with the parent sender" do
      refute Inbox.domains_aligned?("tuist.dev", "eng.tuist.dev")
    end

    test "unrelated and lookalike domains do not align" do
      refute Inbox.domains_aligned?("tuist.dev", "evil.example")
      refute Inbox.domains_aligned?("nottuist.dev", "tuist.dev")
      refute Inbox.domains_aligned?("tuist.dev.evil.example", "tuist.dev")
    end
  end

  describe "authorized_sender?/1" do
    test "authorizes an allowed-domain sender backed by a verified DKIM signature" do
      stub(Dkim, :verified_domains, fn _raw -> ["tuist.dev"] end)

      assert Inbox.authorized_sender?(parse_from("Teammate <teammate@tuist.dev>"))
      assert Inbox.authorized_sender?(parse_from("Teammate@Tuist.DEV"))
    end

    test "rejects an allowed-domain sender with no valid DKIM signature (spoofing)" do
      stub(Dkim, :verified_domains, fn _raw -> [] end)

      refute Inbox.authorized_sender?(parse_from("ceo@tuist.dev"))
    end

    test "rejects an allowed-domain sender whose DKIM domain is not allowed/aligned" do
      stub(Dkim, :verified_domains, fn _raw -> ["evil.example"] end)

      refute Inbox.authorized_sender?(parse_from("ceo@tuist.dev"))
    end

    test "authorizes a subdomain sender via a parent-domain DKIM signature" do
      stub(Dkim, :verified_domains, fn _raw -> ["tuist.dev"] end)

      assert Inbox.authorized_sender?(parse_from("ci@eng.tuist.dev"))
    end

    test "authorizes an account sender backed by an aligned DKIM signature" do
      stub(Dkim, :verified_domains, fn _raw -> ["acme.example"] end)
      insert_account!(%{primary_domain: "acme.example"})

      assert Inbox.authorized_sender?(parse_from("buyer@acme.example"))
      assert Inbox.authorized_sender?(parse_from("buyer@support.acme.example"))
    end

    test "rejects an account-domain sender without a DKIM signature (spoofing)" do
      stub(Dkim, :verified_domains, fn _raw -> [] end)
      insert_account!(%{primary_domain: "acme.example"})

      refute Inbox.authorized_sender?(parse_from("cto@acme.example"))
      refute Inbox.authorized_sender?(parse_from("buyer@support.acme.example"))
    end

    test "rejects an account-domain sender signed only by another domain" do
      stub(Dkim, :verified_domains, fn _raw -> ["evil.example"] end)
      insert_account!(%{primary_domain: "acme.example"})

      refute Inbox.authorized_sender?(parse_from("cto@acme.example"))
    end

    test "rejects a spoofed account-domain envelope sender" do
      stub(Dkim, :verified_domains, fn _raw -> ["evil.example"] end)
      insert_account!(%{primary_domain: "acme.example"})

      email = EmailParser.parse("From: m@evil.example\nSubject: Hi\n\nBody", %{"from" => "a@acme.example"})

      refute Inbox.authorized_sender?(email)
    end

    test "rejects an unsigned sender that matches an account contact" do
      stub(Dkim, :verified_domains, fn _raw -> [] end)
      account = insert_account!(%{primary_domain: "acme.example"})
      insert_contact!(account, %{email: "contact-#{System.unique_integer([:positive])}@evil.example"})
      [contact] = Inbox.list_account_contacts(account.id)

      refute Inbox.authorized_sender?(parse_from(contact.email))
    end

    test "does not authorize by the SMTP envelope sender when the From header is absent" do
      stub(Dkim, :verified_domains, fn _raw -> ["tuist.dev"] end)
      email = EmailParser.parse("Subject: Hi\n\nBody", %{"from" => "teammate@tuist.dev"})

      refute Inbox.authorized_sender?(email)
    end

    test "rejects a contact's envelope sender paired with another signed sender at the same provider" do
      stub(Dkim, :verified_domains, fn _raw -> ["gmail.example"] end)
      account = insert_account!(%{primary_domain: "acme.example"})
      contact = "alice-#{System.unique_integer([:positive])}@gmail.example"
      insert_contact!(account, %{email: contact})

      email = EmailParser.parse("From: bob@gmail.example\nSubject: Hi\n\nBody", %{"from" => contact})

      refute Inbox.authorized_sender?(email)
      assert Inbox.authorized_sender?(parse_from(contact))
    end

    test "rejects a From field the DKIM verifier and the parser could read differently" do
      stub(Dkim, :verified_domains, fn _raw -> ["gmail.example"] end)
      account = insert_account!(%{primary_domain: "acme.example"})
      contact = "alice-#{System.unique_integer([:positive])}@gmail.example"
      insert_contact!(account, %{email: contact})

      spaced = EmailParser.parse("From: #{contact}\r\nFrom : bob@gmail.example\r\nSubject: Hi\r\n\r\nBody", %{})
      doubled = EmailParser.parse("From: bob@gmail.example\r\nFrom: #{contact}\r\nSubject: Hi\r\n\r\nBody", %{})
      two_addresses = parse_from("#{contact}, bob@gmail.example")

      refute Inbox.authorized_sender?(spaced)
      refute Inbox.authorized_sender?(doubled)
      refute Inbox.authorized_sender?(two_addresses)
    end

    test "rejects a From the parser misses, so it never falls back to the envelope sender" do
      stub(Dkim, :verified_domains, fn _raw -> ["gmail.example"] end)
      account = insert_account!(%{primary_domain: "acme.example"})
      contact = "alice-#{System.unique_integer([:positive])}@gmail.example"
      insert_contact!(account, %{email: contact})

      leading_blank = EmailParser.parse("\r\nFrom: bob@gmail.example\r\nSubject: Hi\r\n\r\nBody", %{"from" => contact})

      bad_date =
        EmailParser.parse("Date: bad\r\nFrom: bob@gmail.example\r\nSubject: Hi\r\n\r\nBody", %{"from" => contact})

      refute Inbox.authorized_sender?(leading_blank)
      assert Inbox.trusted_addresses(leading_blank) == []
      assert [%{email: "bob@gmail.example"}] = bad_date.from
      refute Inbox.authorized_sender?(bad_date)
    end

    test "authorizes a From whose quoted display name repeats the address" do
      stub(Dkim, :verified_domains, fn _raw -> ["acme.example"] end)
      insert_account!(%{primary_domain: "acme.example"})

      assert Inbox.authorized_sender?(parse_from(~s("john@acme.example" <john@acme.example>)))
      assert Inbox.authorized_sender?(parse_from(~s("Ops @ Acme" <ops@acme.example>)))
    end
  end

  describe "trusted_addresses/1" do
    test "keeps only recipients in headers an aligned signature covers" do
      stub(Dkim, :verified_signatures, fn _raw ->
        [
          %{domain: "acme.example", signed_headers: ["from", "to", "subject"]},
          %{domain: "evil.example", signed_headers: ["from", "to", "cc"]}
        ]
      end)

      email =
        EmailParser.parse(
          "From: Maya <Maya@acme.example>\nTo: buyer@acme.example\nCc: mallory@evil.example\nReply-To: x@evil.example\nSubject: Hi\n\nBody",
          %{}
        )

      assert Inbox.trusted_addresses(email) == ["maya@acme.example", "buyer@acme.example"]
    end

    test "is empty when the sender is not a single plain From address" do
      stub(Dkim, :verified_signatures, fn _raw -> [%{domain: "acme.example", signed_headers: ["from", "to"]}] end)

      email = EmailParser.parse("Subject: Hi\n\nBody", %{"from" => "maya@acme.example"})

      assert Inbox.trusted_addresses(email) == []
    end

    test "rejects a sender that matches no allowed domain or account" do
      stub(Dkim, :verified_domains, fn _raw -> [] end)

      refute Inbox.authorized_sender?(parse_from("attacker@example.com"))
    end

    test "rejects a malformed sender" do
      stub(Dkim, :verified_domains, fn _raw -> [] end)

      refute Inbox.authorized_sender?(parse_from("not-an-email"))
    end
  end

  describe "find_account/1" do
    test "matches by contact email" do
      account = insert_account!(%{primary_domain: "acme.example"})
      insert_contact!(account, %{email: "maya@acme.example"})

      assert %{account: ^account, matched_on: %{"type" => "contact_email", "value" => "maya@acme.example"}} =
               Inbox.find_account(["maya@acme.example"])
    end

    test "matches by primary domain" do
      account = insert_account!(%{primary_domain: "acme.example"})

      assert %{account: ^account, matched_on: %{"type" => "primary_domain"}} =
               Inbox.find_account(["buyer@acme.example"])
    end

    test "matches by primary domain for sender subdomains" do
      account = insert_account!(%{primary_domain: "acme.example"})

      assert %{account: ^account, matched_on: %{"type" => "primary_domain"}} =
               Inbox.find_account(["buyer@support.acme.example"])

      assert %{} = Inbox.find_account(["buyer@a.eu.acme.example"])
    end

    test "does not match a domain that only ends in the same letters" do
      insert_account!(%{primary_domain: "acme.example"})

      assert nil == Inbox.find_account(["buyer@evilacme.example"])
      assert nil == Inbox.find_account(["buyer@acme.example.evil.example"])
    end

    test "returns nil when no account matches" do
      assert nil == Inbox.find_account(["buyer@example.com"])
    end

    test "ignores internal atlas.tuist.dev addresses" do
      _account = insert_account!(%{primary_domain: "atlas.tuist.dev"})

      assert nil == Inbox.find_account(["inbox@atlas.tuist.dev", "buyer@unknown.example"])
    end
  end

  describe "store_email_event/2" do
    test "creates an email timeline event" do
      account = insert_account!(%{primary_domain: "acme.example"})

      raw_email = """
      Message-ID: <store-test-123@acme.example>
      Date: Thu, 07 May 2026 15:30:00 +0200
      From: "Maya Chen" <maya@acme.example>
      To: inbox@atlas.tuist.dev
      Subject: Renewal planning

      Can we schedule the renewal planning session?
      """

      email = EmailParser.parse(raw_email, %{"from" => "maya@acme.example", "to" => "inbox@atlas.tuist.dev"})

      params = %{
        "account_id" => account.id,
        "title" => "Renewal planning email",
        "summary" => "Maya asked to schedule a renewal planning session.",
        "markdown" => "## Follow-up\n\nSchedule the session.",
        "participants" => [%{"email" => "maya@acme.example", "name" => "Maya Chen", "role" => "sender"}],
        "occurred_at" => "2026-05-07T13:30:00Z",
        "matched_on" => %{"type" => "contact_email", "value" => "maya@acme.example"}
      }

      assert {:ok, %Event{} = event} = Inbox.store_email_event(email, params)
      assert event.account_id == account.id
      assert event.source == "email"
      assert event.kind == "email"
      assert event.external_id == "message-id:store-test-123@acme.example"
      assert event.title == "Renewal planning email"
      assert event.body =~ "Maya asked to schedule"
      assert event.body =~ "## Follow-up"
      assert event.occurred_at == ~U[2026-05-07 13:30:00Z]
      assert event.metadata["matched_on"] == %{"type" => "contact_email", "value" => "maya@acme.example"}

      assert event.metadata["agent_participants"] == [
               %{"email" => "maya@acme.example", "name" => "Maya Chen", "role" => "sender"}
             ]

      assert event.metadata["envelope"] == %{"from" => "maya@acme.example", "to" => "inbox@atlas.tuist.dev"}
    end

    test "is idempotent for the same message-id" do
      account = insert_account!(%{primary_domain: "acme.example"})

      raw_email = "Message-ID: <idem-123@acme.example>\nFrom: maya@acme.example\n\nHello"
      email = EmailParser.parse(raw_email, %{})
      params = %{"account_id" => account.id, "title" => "T", "summary" => "S"}

      {:ok, event1} = Inbox.store_email_event(email, params)
      {:ok, event2} = Inbox.store_email_event(email, params)

      assert event1.id == event2.id
    end
  end

  describe "list_account_contacts/1" do
    test "returns all contacts for an account ordered by name" do
      account = insert_account!(%{primary_domain: "acme.example"})
      insert_contact!(account, %{full_name: "Zara Ali", email: "zara@acme.example"})
      insert_contact!(account, %{full_name: "Aaron Lee", email: "aaron@acme.example"})

      contacts = Inbox.list_account_contacts(account.id)

      assert length(contacts) == 2
      assert Enum.map(contacts, & &1.full_name) == ["Aaron Lee", "Zara Ali"]
    end

    test "returns an empty list when the account has no contacts" do
      account = insert_account!(%{})

      assert [] = Inbox.list_account_contacts(account.id)
    end
  end

  describe "upsert_contact/2" do
    test "creates a new contact when none exists" do
      account = insert_account!(%{primary_domain: "acme.example"})

      assert {:ok, contact} =
               Inbox.upsert_contact(account.id, %{
                 "email" => "maya@acme.example",
                 "full_name" => "Maya Chen",
                 "title" => "Procurement Manager",
                 "notes" => "Key decision-maker on the renewal."
               })

      assert contact.email == "maya@acme.example"
      assert contact.full_name == "Maya Chen"
      assert contact.title == "Procurement Manager"
      assert contact.notes == "Key decision-maker on the renewal."
      assert contact.account_id == account.id
    end

    test "fills in a blank title and notes of an existing contact" do
      account = insert_account!(%{primary_domain: "acme.example"})
      insert_contact!(account, %{email: "maya@acme.example", full_name: "Maya Chen"})

      assert {:ok, updated} =
               Inbox.upsert_contact(account.id, %{
                 "email" => "maya@acme.example",
                 "full_name" => "Maya Chen",
                 "title" => "VP Procurement",
                 "notes" => "Now confirmed as VP."
               })

      assert updated.full_name == "Maya Chen"
      assert updated.title == "VP Procurement"
      assert updated.notes == "Now confirmed as VP."
    end

    test "skips internal atlas.tuist.dev addresses" do
      account = insert_account!(%{})

      assert {:ok, :skipped} =
               Inbox.upsert_contact(account.id, %{
                 "email" => "inbox@atlas.tuist.dev",
                 "full_name" => "Inbox"
               })

      assert [] = Inbox.list_account_contacts(account.id)
    end

    test "normalises email to lowercase" do
      account = insert_account!(%{primary_domain: "acme.example"})

      {:ok, contact} =
        Inbox.upsert_contact(account.id, %{
          "email" => "Maya@Acme.EXAMPLE",
          "full_name" => "Maya Chen"
        })

      assert contact.email == "maya@acme.example"
    end
  end

  describe "ingest_email/2" do
    test "captures a matching account email as an account event" do
      account = insert_account!(%{primary_domain: "acme.example"})
      insert_contact!(account, %{full_name: "Maya Chen", email: "maya@acme.example"})

      raw_email = """
      Message-ID: <renewal-123@acme.example>
      Date: Thu, 07 May 2026 15:30:00 +0200
      From: "Maya Chen" <maya@acme.example>
      To: inbox@atlas.tuist.dev
      Subject: Renewal planning

      Can we schedule the renewal planning session next week?
      """

      stub(Dkim, :verified_domains, fn _raw -> ["acme.example"] end)

      stub(EmailEventAgent, :run, fn email ->
        assert email.subject == "Renewal planning"

        {:ok, event} =
          Inbox.store_email_event(email, %{
            "account_id" => account.id,
            "title" => "Renewal planning email",
            "summary" => "Maya asked to schedule a renewal planning session next week.",
            "markdown" => "## Follow-up\n\nSchedule the renewal planning session.",
            "participants" => [%{"email" => "maya@acme.example", "name" => "Maya Chen", "role" => "sender"}],
            "occurred_at" => "2026-05-07T13:30:00Z",
            "matched_on" => %{"type" => "contact_email", "value" => "maya@acme.example"}
          })

        {:ok, %{status: "captured", event_id: event.id, account_id: event.account_id}}
      end)

      assert {:ok, %Event{} = event} = Inbox.ingest_email(raw_email)
      assert event.account_id == account.id
      assert event.source == "email"
      assert event.kind == "email"
      assert event.external_id == "message-id:renewal-123@acme.example"
      assert event.title == "Renewal planning email"
      assert event.body =~ "Maya asked to schedule"
      assert event.body =~ "## Follow-up"
      assert event.metadata["matched_on"] == %{"type" => "contact_email", "value" => "maya@acme.example"}
      assert [%{"email" => "maya@acme.example"}] = event.metadata["agent_participants"]
    end

    test "stores PDF attachments as account documents after capturing the event" do
      account = insert_account!(%{primary_domain: "acme.example"})
      pdf_body = "%PDF-1.4\n1 0 obj\n<<>>\nendobj\n%%EOF\n"
      encoded_pdf = Base.encode64(pdf_body)

      raw_email = """
      Message-ID: <renewal-pdf-123@acme.example>
      Date: Thu, 07 May 2026 15:30:00 +0200
      From: "Maya Chen" <maya@acme.example>
      To: inbox@atlas.tuist.dev
      Subject: Signed renewal
      Content-Type: multipart/mixed; boundary="mixed-boundary"

      --mixed-boundary
      Content-Type: text/plain; charset=UTF-8

      Please find the signed renewal attached.
      --mixed-boundary
      Content-Type: application/pdf; name="signed-renewal.pdf"
      Content-Disposition: attachment; filename="signed-renewal.pdf"
      Content-Transfer-Encoding: base64

      #{encoded_pdf}
      --mixed-boundary--
      """

      stub(Dkim, :verified_domains, fn _raw -> ["acme.example"] end)

      stub(EmailEventAgent, :run, fn email ->
        {:ok, event} =
          Inbox.store_email_event(email, %{
            "account_id" => account.id,
            "title" => "Signed renewal email",
            "summary" => "Maya sent the signed renewal.",
            "matched_on" => %{"type" => "primary_domain", "value" => "acme.example"}
          })

        {:ok, %{status: "captured", event_id: event.id, account_id: event.account_id}}
      end)

      assert {:ok, %Event{} = event} = Inbox.ingest_email(raw_email)

      assert [document] = Repo.all(Document)
      assert document.account_id == account.id
      assert document.source == "email"
      assert document.status == "uploaded"
      assert document.original_filename == "signed-renewal.pdf"
      assert document.content_type == "application/pdf"
      assert document.byte_size == byte_size(pdf_body)
      assert document.attributes["email"]["event_id"] == event.id
      assert document.attributes["email"]["message_id"] == "renewal-pdf-123@acme.example"
      assert document.attributes["email"]["attachment_filename"] == "signed-renewal.pdf"
      assert event.metadata["attachment_document_ids"] == [document.id]

      assert_enqueued(worker: ProcessDocument, args: %{"document_id" => document.id})
    end

    test "does not duplicate attachment documents when the same email is retried" do
      account = insert_account!(%{primary_domain: "acme.example"})
      pdf_body = "%PDF-1.4\n%%EOF\n"

      raw_email = """
      Message-ID: <renewal-pdf-idem@acme.example>
      From: "Maya Chen" <maya@acme.example>
      To: inbox@atlas.tuist.dev
      Subject: Signed renewal
      Content-Type: multipart/mixed; boundary="mixed-boundary"

      --mixed-boundary
      Content-Type: text/plain; charset=UTF-8

      Please find the signed renewal attached.
      --mixed-boundary
      Content-Type: application/pdf; name="signed-renewal.pdf"
      Content-Disposition: attachment; filename="signed-renewal.pdf"
      Content-Transfer-Encoding: base64

      #{Base.encode64(pdf_body)}
      --mixed-boundary--
      """

      stub(Dkim, :verified_domains, fn _raw -> ["acme.example"] end)

      stub(EmailEventAgent, :run, fn email ->
        {:ok, event} =
          Inbox.store_email_event(email, %{
            "account_id" => account.id,
            "title" => "Signed renewal email",
            "summary" => "Maya sent the signed renewal."
          })

        {:ok, %{status: "captured", event_id: event.id, account_id: event.account_id}}
      end)

      assert {:ok, %Event{id: event_id}} = Inbox.ingest_email(raw_email)
      document = Repo.one!(Document)
      event = Repo.get!(Event, event_id)

      event
      |> Event.changeset(%{metadata: Map.delete(event.metadata, "attachment_document_ids")})
      |> Repo.update!()

      assert {:ok, %Event{id: ^event_id}} = Inbox.ingest_email(raw_email)

      assert Repo.aggregate(Document, :count) == 1
      assert Repo.get!(Event, event_id).metadata["attachment_document_ids"] == [document.id]
    end

    # Forwards from an internal address to inbox@atlas.tuist.dev (a common way
    # to shove personal PDFs into the library) have no external counterparty
    # for the agent to reason about. Sending them through the LLM only invites
    # the agent to spin without submitting; short-circuit and store the PDFs
    # deterministically.
    test "skips the agent and stores attachments for internal-only forwards" do
      pdf_body = "%PDF-1.4\n1 0 obj\n<<>>\nendobj\n%%EOF\n"

      raw_email = """
      Message-ID: <unassigned-pdf-123@tuist.dev>
      From: "Pedro" <pedro@tuist.dev>
      To: inbox@atlas.tuist.dev
      Subject: Fwd: company document
      Content-Type: multipart/mixed; boundary="mixed-boundary"

      --mixed-boundary
      Content-Type: text/plain; charset=UTF-8

      Please process this document.
      --mixed-boundary
      Content-Type: application/pdf; name="company-document.pdf"
      Content-Disposition: attachment; filename="company-document.pdf"
      Content-Transfer-Encoding: base64

      #{Base.encode64(pdf_body)}
      --mixed-boundary--
      """

      stub(Dkim, :verified_domains, fn _raw -> ["tuist.dev"] end)
      reject(&EmailEventAgent.run/1)

      assert {:ok, %{status: :documents_captured, reason: :internal_email, documents: [document]}} =
               Inbox.ingest_email(raw_email)

      document = Repo.get!(Document, document.id)
      assert document.account_id == nil
      assert document.source == "email"
      assert document.status == "uploaded"
      assert document.original_filename == "company-document.pdf"
      assert document.content_type == "application/pdf"
      assert document.byte_size == byte_size(pdf_body)
      assert document.attributes["email"]["event_external_id"] == "message-id:unassigned-pdf-123@tuist.dev"
      assert document.attributes["email"]["message_id"] == "unassigned-pdf-123@tuist.dev"
      assert document.attributes["email"]["routing_reason"] == "internal_email"
      assert document.attributes["email"]["attachment_filename"] == "company-document.pdf"
      assert Repo.aggregate(Event, :count) == 0

      assert_enqueued(worker: ProcessDocument, args: %{"document_id" => document.id})

      assert {:ok, %{status: :documents_captured, documents: [%Document{id: document_id}]}} =
               Inbox.ingest_email(raw_email)

      assert document_id == document.id
      assert Repo.aggregate(Document, :count) == 1
    end

    # Forwarding the same PDF twice — for example replying on the same thread
    # so both the original and the reply CC inbox@atlas.tuist.dev — used to
    # crash on the documents_storage_bucket_storage_key_index unique
    # constraint. The storage key is checksum-derived, so the second insert
    # hit a duplicate row that the message-id-scoped lookup could not see.
    # Deduplicate globally on the unmatched path so the second forward
    # returns the existing document instead of blowing up.
    test "reuses an existing document when the same PDF arrives on a different email" do
      pdf_body = "%PDF-1.4\n1 0 obj\n<<>>\nendobj\n%%EOF\n"

      raw_email_one = """
      Message-ID: <fwd-first@tuist.dev>
      From: "Pedro" <pedro@tuist.dev>
      To: inbox@atlas.tuist.dev
      Subject: Fwd: contract copy
      Content-Type: multipart/mixed; boundary="mixed-boundary"

      --mixed-boundary
      Content-Type: text/plain; charset=UTF-8

      First forward.
      --mixed-boundary
      Content-Type: application/pdf; name="contract.pdf"
      Content-Disposition: attachment; filename="contract.pdf"
      Content-Transfer-Encoding: base64

      #{Base.encode64(pdf_body)}
      --mixed-boundary--
      """

      raw_email_two = """
      Message-ID: <fwd-second@tuist.dev>
      From: "Pedro" <pedro@tuist.dev>
      To: inbox@atlas.tuist.dev
      Subject: Fwd: contract copy (retry)
      Content-Type: multipart/mixed; boundary="mixed-boundary"

      --mixed-boundary
      Content-Type: text/plain; charset=UTF-8

      Second forward with the same attachment.
      --mixed-boundary
      Content-Type: application/pdf; name="contract.pdf"
      Content-Disposition: attachment; filename="contract.pdf"
      Content-Transfer-Encoding: base64

      #{Base.encode64(pdf_body)}
      --mixed-boundary--
      """

      stub(Dkim, :verified_domains, fn _raw -> ["tuist.dev"] end)
      reject(&EmailEventAgent.run/1)

      assert {:ok, %{status: :documents_captured, documents: [first]}} = Inbox.ingest_email(raw_email_one)

      assert {:ok, %{status: :documents_captured, documents: [%Document{id: second_id}]}} =
               Inbox.ingest_email(raw_email_two)

      assert second_id == first.id
      assert Repo.aggregate(Document, :count) == 1
    end

    test "a PDF Atlas already stores is reused, but never across accounts" do
      n = System.unique_integer([:positive])
      acme = insert_account!(%{primary_domain: "acme#{n}.example"})
      beta = insert_account!(%{primary_domain: "beta#{n}.example"})
      stub(Dkim, :verified_domains, fn _raw -> ["acme#{n}.example", "tuist.dev"] end)

      stub(EmailEventAgent, :run, fn email ->
        {:ok, event} =
          Inbox.store_email_event(email, %{"account_id" => acme.id, "title" => "Mail", "summary" => "Mail."})

        {:ok, %{status: "captured", event_id: event.id}}
      end)

      pdf = &"%PDF-1.4 #{&1} #{n}"

      # Saved by a person, not by the inbox.
      saved = fn name, account ->
        attrs = %{"original_filename" => "#{name}.pdf", "content_type" => "application/pdf", "source" => "upload"}
        {:ok, document} = Documents.create_from_binary(pdf.(name), Map.put(attrs, "account_id", account && account.id))
        Repo.reload!(document)
      end

      # Uploaded through a signed URL, so stored under a random key.
      upload = fn name, account ->
        attrs = %{"original_filename" => "#{name}.pdf", "content_type" => "application/pdf"}
        attrs = Map.put(attrs, "account_id", account && account.id)
        {:ok, %{document: document}} = Documents.create_pending_upload(attrs)
        {:ok, _object} = Documents.Storage.put_object(document.storage_key, pdf.(name))
        {:ok, document} = Documents.finalize_pending_upload(document.id)
        document
      end

      [ours, _theirs, unassigned, uploaded, _their_upload] =
        documents = [
          saved.("ours", acme),
          saved.("theirs", beta),
          saved.("nobodys", nil),
          upload.("uploaded", acme),
          upload.("their-upload", beta)
        ]

      ingest = fn from, id, names ->
        parts =
          for name <- names do
            """
            --mixed-boundary
            Content-Type: application/pdf; name="#{name}.pdf"
            Content-Disposition: attachment; filename="#{name}.pdf"
            Content-Transfer-Encoding: base64

            #{Base.encode64(pdf.(name))}
            """
          end

        Inbox.ingest_email("""
        Message-ID: <#{id}-#{n}@acme.example>
        From: #{from}
        To: inbox@atlas.tuist.dev
        Subject: Documents
        Content-Type: multipart/mixed; boundary="mixed-boundary"

        #{parts}--mixed-boundary--
        """)
      end

      customer = "maya@acme#{n}.example"
      all = ["ours", "theirs", "nobodys", "uploaded", "their-upload", "new"]

      assert {:ok, %Event{account_id: account_id} = event} = ingest.(customer, "first", all)
      assert account_id == acme.id
      assert [_, _, _, new_id] = ids = event.metadata["attachment_document_ids"]
      assert Enum.take(ids, 3) == [ours.id, unassigned.id, uploaded.id]
      assert Repo.get!(Document, new_id).account_id == acme.id

      # A second mail with the same files links the same documents.
      assert {:ok, %Event{} = second} = ingest.(customer, "second", all)
      assert second.id != event.id
      assert second.metadata["attachment_document_ids"] == ids

      assert {:ok, %Event{} = third} = ingest.(customer, "third", ["theirs", "their-upload"])
      refute Map.has_key?(third.metadata, "attachment_document_ids")

      # Mail without an account links no account's document.
      assert {:ok, %{status: :documents_captured, documents: [%{id: id}]}} = ingest.("staff@tuist.dev", "fourth", all)
      assert id == unassigned.id
      assert {:ignored, :internal_email} = ingest.("staff@tuist.dev", "fifth", ["theirs"])

      # Processing can assign the account later. Only a retry of the same mail
      # still finds the document it stored.
      assert {:ok, %{documents: [%{id: own_id} = own]}} = ingest.("staff@tuist.dev", "sixth", ["later"])
      own |> Ecto.Changeset.change(account_id: beta.id) |> Repo.update!()
      assert {:ok, %{documents: [%{id: ^own_id}]}} = ingest.("staff@tuist.dev", "sixth", ["later"])
      assert {:ignored, :internal_email} = ingest.("staff@tuist.dev", "seventh", ["later"])

      # An account's own copy wins over older copies.
      [_, _, copy] = copies = for account <- [beta, nil, acme], do: upload.("copies", account)
      assert {:ok, %Event{} = event} = ingest.(customer, "eighth", ["copies"])
      assert event.metadata["attachment_document_ids"] == [copy.id]

      # Reusing the Message-ID of another account's mail does not reach its PDF.
      theirs =
        "shared-id"
        |> saved.(beta)
        |> Ecto.Changeset.change(
          source: "email",
          attributes: %{"email" => %{"event_external_id" => "message-id:ninth-#{n}@acme.example"}}
        )
        |> Repo.update!()

      assert {:ignored, :internal_email} = ingest.("staff@tuist.dev", "ninth", ["shared-id"])

      documents = documents ++ copies ++ [theirs]
      assert Enum.map(documents, &Repo.reload!/1) == documents
      assert Repo.aggregate(Document, :count) == 11
    end

    test "returns the stored event when the agent echoes a malformed event id" do
      account = insert_account!(%{primary_domain: "acme.example"})
      insert_contact!(account, %{full_name: "Maya Chen", email: "maya@acme.example"})

      raw_email = """
      Message-ID: <renewal-456@acme.example>
      Date: Thu, 07 May 2026 15:30:00 +0200
      From: "Maya Chen" <maya@acme.example>
      To: inbox@atlas.tuist.dev
      Subject: Renewal planning

      Can we schedule the renewal planning session next week?
      """

      stub(Dkim, :verified_domains, fn _raw -> ["acme.example"] end)

      stub(EmailEventAgent, :run, fn email ->
        {:ok, event} =
          Inbox.store_email_event(email, %{
            "account_id" => account.id,
            "title" => "Renewal planning email",
            "summary" => "Maya asked to schedule a renewal planning session next week."
          })

        {:ok, %{status: "captured", event_id: String.slice(event.id, 0, 35), account_id: event.account_id}}
      end)

      assert {:ok, %Event{} = event} = Inbox.ingest_email(raw_email)
      assert event.account_id == account.id
      assert event.external_id == "message-id:renewal-456@acme.example"
    end

    test "ignores authorized emails that the agent classifies as not_account" do
      _account = insert_account!(%{primary_domain: "acme.example"})

      raw_email = """
      From: "Maya" <maya@acme.example>
      To: inbox@atlas.tuist.dev
      Subject: Vendor pitch

      Hello.
      """

      stub(Dkim, :verified_domains, fn _raw -> ["acme.example"] end)

      stub(EmailEventAgent, :run, fn _email ->
        {:ok, %{status: "ignored", reason: "not_account"}}
      end)

      assert {:ignored, :not_account} = Inbox.ingest_email(raw_email)
    end

    test "keeps a PDF from an email that the agent classifies as not_account" do
      _account = insert_account!(%{primary_domain: "acme.example"})

      raw_email = """
      Message-ID: <vendor-pdf@acme.example>
      From: maya@acme.example
      To: inbox@atlas.tuist.dev
      Subject: Vendor offer
      Content-Type: application/pdf; name="offer.pdf"
      Content-Disposition: attachment; filename="offer.pdf"
      Content-Transfer-Encoding: base64

      #{Base.encode64("%PDF-1.4\nvendor offer\n%%EOF\n")}
      """

      stub(Dkim, :verified_domains, fn _raw -> ["acme.example"] end)
      stub(EmailEventAgent, :run, fn _email -> {:ok, %{status: "ignored", reason: "not_account"}} end)

      {:ok, row} = Inbox.persist_inbound(raw_email)

      assert {:ok, %{status: :documents_captured, reason: :not_account, documents: [document]}} =
               Inbox.process_inbound(row.id)

      document = Repo.get!(Document, document.id)
      assert document.account_id == nil
      assert document.attributes["email"]["routing_reason"] == "not_account"
      assert Repo.get!(InboxEmail, row.id).status == "processed"
    end

    test "ignores emails from senders that are not authorized" do
      raw_email = """
      From: attacker@example.com
      To: inbox@atlas.tuist.dev
      Subject: Spoofed

      Hello.
      """

      stub(Dkim, :verified_domains, fn _raw -> [] end)
      reject(&EmailEventAgent.run/1)

      assert {:ignored, :unauthorized_sender} = Inbox.ingest_email(raw_email)
    end

    test "propagates agent errors" do
      _account = insert_account!(%{primary_domain: "acme.example"})

      raw_email = "From: maya@acme.example\nTo: inbox@atlas.tuist.dev\n\nHello."

      stub(Dkim, :verified_domains, fn _raw -> ["acme.example"] end)
      stub(EmailEventAgent, :run, fn _email -> {:error, :llm_not_configured} end)

      assert {:error, :llm_not_configured} = Inbox.ingest_email(raw_email)
    end

    # Even for legitimate customer replies, the classifier agent occasionally
    # runs out of turns without submitting a result. When that happens with an
    # attachment on the wire, dropping the PDF is worse than storing it as
    # unmatched: the timeline entry is recoverable later, but a lost PDF is
    # not. Fall back to the unmatched-attachment path so no evidence is lost.
    test "falls back to storing attachments when the agent submits no result" do
      pdf_body = "%PDF-1.4\n1 0 obj\n<<>>\nendobj\n%%EOF\n"

      raw_email = """
      Message-ID: <no-result-1@acme.example>
      From: "Maya" <maya@acme.example>
      To: inbox@atlas.tuist.dev
      Subject: Signed renewal
      Content-Type: multipart/mixed; boundary="mixed-boundary"

      --mixed-boundary
      Content-Type: text/plain; charset=UTF-8

      Please find attached.
      --mixed-boundary
      Content-Type: application/pdf; name="signed-renewal.pdf"
      Content-Disposition: attachment; filename="signed-renewal.pdf"
      Content-Transfer-Encoding: base64

      #{Base.encode64(pdf_body)}
      --mixed-boundary--
      """

      _account = insert_account!(%{primary_domain: "acme.example"})

      stub(Dkim, :verified_domains, fn _raw -> ["acme.example"] end)
      stub(EmailEventAgent, :run, fn _email -> {:error, :no_result_submitted} end)

      assert {:ok, %{status: :documents_captured, reason: :agent_no_result, documents: [document]}} =
               Inbox.ingest_email(raw_email)

      document = Repo.get!(Document, document.id)
      assert document.account_id == nil
      assert document.source == "email"
      assert document.original_filename == "signed-renewal.pdf"
      assert document.attributes["email"]["routing_reason"] == "agent_no_result"
      assert Repo.aggregate(Event, :count) == 0
    end
  end

  # A signature proves who wrote a message, not that it was sent to Atlas:
  # anyone who received it can replay it. These tests sign real messages and
  # run the agent's real tools the way the most permissive model would, with
  # every participant.
  describe "what a verified email may change" do
    setup do
      n = System.unique_integer([:positive])
      key = :public_key.generate_key({:rsa, 2048, 65_537})

      {:SubjectPublicKeyInfo, der, :not_encrypted} =
        :public_key.pem_entry_encode(:SubjectPublicKeyInfo, {:RSAPublicKey, elem(key, 2), elem(key, 3)})

      stub(Dkim.Resolver, :public_keys, fn _selector, _domain -> [%{key_type: :rsa, der: der}] end)

      %{
        key: key,
        acme: insert_account!(%{primary_domain: "acme#{n}.example"}),
        beta: insert_account!(%{primary_domain: "beta#{n}.example"}),
        sender: "maya@acme#{n}.example",
        colleague: "buyer@acme#{n}.example",
        outsider: "outsider#{n}@elsewhere.example",
        beta_domain: "beta#{n}.example"
      }
    end

    test "a replayed message does not turn its recipient into a contact", ctx do
      %{sender: sender, outsider: outsider} = ctx

      for headers <- [
            [{"To", outsider}],
            # Atlas parses the envelope recipient, the inbox, when To holds no address.
            [{"Cc", outsider}],
            [{"To", "undisclosed-recipients:;"}, {"Cc", outsider}],
            # A display name is the other party's own text, not a recipient.
            [{"To", ~s("e\\" <x@tuist.dev>, \\"" <#{outsider}>)}, {"Cc", outsider}],
            [{"To", "x@tuist.dev <#{outsider}>"}],
            [{"To", ~s(" <x@tuist.dev>, <#{outsider}>)}, {"Cc", outsider}],
            # The customer's reply to an outsider who copied us.
            [{"To", outsider}, {"Cc", "teammate@tuist.dev"}],
            [{"To", "#{outsider}, inbox@atlas.tuist.dev"}],
            # A product invitation sent to the inbox on the outsider's behalf.
            [{"To", "inbox@atlas.tuist.dev"}, {"Reply-To", outsider}]
          ] do
        assert {:ok, %Event{} = event} = ingest_signed(ctx, [{"From", sender} | headers])
        assert event.account_id == ctx.acme.id
        assert contact_emails(ctx.acme) == [sender]
      end

      assert Inbox.sender_check(EmailParser.parse(sign_email(ctx, [{"From", outsider}]))) == {:error, "unknown_sender"}
    end

    test "a staff reply adds the customer it copies but not the stranger it answers", ctx do
      for headers <- [
            [{"To", ctx.outsider}, {"Cc", "#{ctx.sender}, colleague@tuist.dev"}],
            [{"To", ctx.sender}, {"Cc", "inbox@atlas.tuist.dev, #{ctx.outsider}"}]
          ] do
        assert {:ok, %Event{} = event} = ingest_signed(ctx, [{"From", "staff@tuist.dev"} | headers])
        assert event.account_id == ctx.acme.id
        assert contact_emails(ctx.acme) == [ctx.sender]
      end

      smuggled = ~s("e\\" <#{ctx.sender}>, \\"" <#{ctx.outsider}>)
      assert {:ignored, _reason} = ingest_signed(ctx, [{"From", "staff@tuist.dev"}, {"To", smuggled}])
    end

    test "a customer cannot file mail on another account or claim its people", ctx do
      known = "known@#{ctx.beta_domain}"
      insert_contact!(ctx.beta, %{email: known})
      headers = [{"From", ctx.sender}, {"To", "inbox@atlas.tuist.dev"}, {"Cc", "#{known}, new@#{ctx.beta_domain}"}]
      assert {:ok, %Event{} = event} = ingest_signed(ctx, headers)
      assert event.account_id == ctx.acme.id
      assert contact_emails(ctx.acme) == [ctx.sender]
      assert contact_emails(ctx.beta) == [known]

      # Someone filed under a company marked as not an account stays there.
      blocked = insert_account!(%{primary_domain: "blocked-#{ctx.beta_domain}"})
      insert_contact!(blocked, %{email: ctx.colleague})
      blocked |> Ecto.Changeset.change(not_an_account_at: DateTime.utc_now(:second)) |> Repo.update!()
      refute Inbox.contact_allowed?(%{}, ctx.acme.id, ctx.colleague)
    end

    test "attachments never join another sender's event with the same Message-ID", ctx do
      headers = fn from ->
        [{"Message-ID", "<shared-#{ctx.beta_domain}>"}, {"From", from}, {"To", "inbox@atlas.tuist.dev"}]
      end

      assert {:ok, %Event{} = event} = ingest_signed(ctx, headers.("ceo@#{ctx.beta_domain}"))
      assert event.account_id == ctx.beta.id

      stub(EmailEventAgent, :run, fn _email -> {:ok, %{status: "captured", event_id: event.id}} end)
      pdf = {"Content-Type", ~s(application/pdf; name="contract.pdf")}
      raw = sign_email(ctx, headers.(ctx.sender) ++ [pdf, {"Content-Disposition", "attachment"}])
      assert {:ok, %{status: :documents_captured, documents: [document]}} = Inbox.ingest_email(raw)
      assert document.account_id == nil
      refute Map.has_key?(Repo.reload!(event).metadata, "attachment_document_ids")
    end

    test "a second copy of a message with a rewritten From is filed with the first", ctx do
      headers = fn from ->
        [
          {"Message-ID", "<twice-#{ctx.beta_domain}>"},
          {"From", from},
          {"To", ctx.colleague},
          {"Cc", "inbox@atlas.tuist.dev"}
        ]
      end

      assert {:ok, %Event{id: id}} = ingest_signed(ctx, headers.("Maya <#{ctx.sender}>"))
      assert {:ok, %Event{id: ^id}} = ingest_signed(ctx, headers.("'Maya' via Sales <sales@tuist.dev>"))
    end

    test "an account that shares its domain with an older one still gets colleagues", ctx do
      newer = insert_account!(%{primary_domain: ctx.acme.primary_domain})
      insert_contact!(newer, %{email: ctx.sender})

      headers = [{"From", ctx.sender}, {"To", "inbox@atlas.tuist.dev"}, {"Cc", ctx.colleague}]
      assert {:ok, %Event{} = event} = ingest_signed(ctx, headers)
      assert event.account_id == newer.id
      assert contact_emails(newer) == Enum.sort([ctx.sender, ctx.colleague])
    end

    test "mail sent to the inbox or a teammate adds colleagues but not outside participants", ctx do
      %{sender: sender, colleague: colleague, outsider: outsider} = ctx
      subsidiary = "lead@eu.#{ctx.acme.primary_domain}"

      for {headers, i} <-
            Enum.with_index([
              [{"To", "inbox@atlas.tuist.dev"}, {"Cc", "COLLEAGUE, #{subsidiary}, #{outsider}"}],
              [{"To", ~s("Buyer, Lead \(Acme\)" <COLLEAGUE>)}, {"Cc", "Atlas <inbox@atlas.tuist.dev>, #{outsider}"}],
              [{"To", "teammate@tuist.dev, #{outsider}"}, {"Cc", "=?utf-8?Q?Jos=C3=A9?= <COLLEAGUE>"}]
            ]) do
        colleague = "#{i}#{colleague}"
        headers = Enum.map(headers, fn {name, value} -> {name, String.replace(value, "COLLEAGUE", colleague)} end)

        assert {:ok, %Event{} = event} = ingest_signed(ctx, [{"From", ~s("Chen, Maya" <#{sender}>)} | headers])
        assert event.account_id == ctx.acme.id
        assert Enum.all?([sender, colleague, subsidiary], &(&1 in contact_emails(ctx.acme)))
        refute outsider in contact_emails(ctx.acme)
      end
    end

    test "mail in Latin-1 is filed with readable names and subject", ctx do
      %{sender: sender, colleague: colleague} = ctx

      # The second message writes the bytes directly, without encoding them.
      for {name, id} <- [{"=?iso-8859-1?Q?Jos=E9?=", "encoded"}, {<<"Jos", 0xE9>>, "raw"}] do
        headers = [
          {"From", "#{name} <#{sender}>"},
          {"To", "inbox@atlas.tuist.dev"},
          {"Cc", name <> " <#{colleague}>"},
          {"Message-ID", "<#{id}-#{sender}>"}
        ]

        assert {:ok, %Event{} = event} = ingest_signed(ctx, headers)
        assert event.account_id == ctx.acme.id
        assert [%{"name" => "José"}] = Repo.get!(Event, event.id).metadata["from"]
      end

      assert contact_emails(ctx.acme) == [colleague, sender]
    end

    test "the preview of unfinished mail writes nothing and matches what processing does", ctx do
      %{sender: sender, colleague: colleague, outsider: outsider} = ctx
      insert_contact!(ctx.acme, %{email: sender})
      inbox = "inbox@atlas.tuist.dev"

      queue = fn headers, attrs ->
        insert_inbox_email!(Map.put(attrs, :raw_email, sign_email(ctx, headers)))
      end

      filed = queue.([{"From", sender}, {"To", inbox}, {"Cc", "#{colleague}, #{outsider}"}], %{})
      refused = queue.([{"From", outsider}, {"To", inbox}], %{})
      internal = queue.([{"From", "staff@tuist.dev"}, {"To", inbox}], %{})
      unmatched = queue.([{"From", "staff@tuist.dev"}, {"To", outsider}], %{})
      support = queue.([{"From", sender}, {"To", Atlas.Support.support_address()}], %{})
      failed = queue.([{"From", sender}, {"To", inbox}], %{status: "failed", last_error: ":timeout"})

      test = self()
      handler = "preview-writes-#{sender}"

      :telemetry.attach(
        handler,
        [:atlas, :repo, :query],
        fn _event, _measurements, %{query: query}, _config ->
          if self() == test and not String.starts_with?(query, "SELECT"), do: send(test, {:wrote, query})
        end,
        nil
      )

      {previews, _meta} = Inbox.preview_unfinished_emails("pending", 1)
      {failures, _meta} = Inbox.preview_unfinished_emails("failed", 1)
      :telemetry.detach(handler)
      refute_received {:wrote, _query}

      previews = Map.new(previews ++ failures, &{&1.id, &1})
      assert %{result: "timeline", new_contacts: [^colleague], existing_contacts: [^sender]} = previews[filed.id]
      assert previews[filed.id].account.id == ctx.acme.id
      refute previews[filed.id].already_captured
      assert %{result: "unverified", reason: "unknown_sender"} = previews[refused.id]
      assert %{result: "internal"} = previews[internal.id]
      assert %{result: "not_filed", reason: "no_matching_account", account: nil} = previews[unmatched.id]
      assert %{result: "support_conversation", already_captured: false} = previews[support.id]
      assert previews[support.id].account.id == ctx.acme.id
      assert %{result: "timeline", last_error: ":timeout"} = previews[failed.id]

      stub_permissive_agent(filed.raw_email)
      assert {:ok, %Event{} = event} = Inbox.process_inbound(filed.id)
      assert event.account_id == ctx.acme.id
      assert contact_emails(ctx.acme) == Enum.sort([sender, colleague])
      assert {:ignored, :unauthorized_sender} = Inbox.process_inbound(refused.id)
      assert {:ignored, :internal_email} = Inbox.process_inbound(internal.id)
      stub_permissive_agent(unmatched.raw_email)
      assert {:ignored, :no_matching_account} = Inbox.process_inbound(unmatched.id)
      assert {:ok, %{thread: thread}} = Inbox.process_inbound(support.id)
      assert thread.account_id == ctx.acme.id

      # The same mail queued again is reported as already filed.
      again = insert_inbox_email!(%{raw_email: filed.raw_email})
      assert previews_by_id()[again.id].already_captured
    end

    test "the preview predicts the account and contacts of harder mail", ctx do
      %{sender: sender, colleague: colleague, outsider: outsider} = ctx
      insert_contact!(ctx.beta, %{email: "ceo@#{ctx.beta_domain}"})
      blocked = insert_account!(%{primary_domain: "blocked-#{ctx.beta_domain}"})
      blocked |> Ecto.Changeset.change(not_an_account_at: DateTime.utc_now(:second)) |> Repo.update!()
      inbox = {"To", "inbox@atlas.tuist.dev"}

      # `added` is the contacts the email adds to the account.
      for {headers, unsigned, accepted?, result, reason, account, added} <- [
            {[{"From", sender}, inbox, {"Cc", "ceo@#{ctx.beta_domain}"}], "", false, "timeline", nil, ctx.acme,
             [sender]},
            {[{"From", sender}, inbox, {"Cc", "x@#{blocked.primary_domain}"}], "", false, "not_filed", "not_account",
             nil, []},
            {[{"From", sender}, inbox], "Cc: #{colleague}\r\n", false, "timeline", nil, ctx.acme, []},
            {[{"From", outsider}, inbox, {"Cc", colleague}], "", true, "timeline", nil, ctx.acme, [outsider, colleague]}
          ] do
        raw = unsigned <> sign_email(ctx, headers)
        row = insert_inbox_email!(%{raw_email: raw})
        if accepted?, do: row |> InboxEmail.accept_sender_changeset(insert_user!([]).id) |> Repo.update!()

        before = contact_emails(ctx.acme)
        preview = previews_by_id()[row.id]
        assert %{result: ^result, reason: ^reason} = preview
        assert (preview.account && preview.account.id) == (account && account.id)
        assert Enum.sort(preview.new_contacts) == Enum.sort(added)

        stub_permissive_agent(raw)
        processed = Inbox.process_inbound(row.id)
        if account, do: assert(elem(processed, 1).account_id == account.id)
        assert contact_emails(ctx.acme) -- before == Enum.sort(added)
      end
    end

    test "the preview sees mail that was already filed or whose Message-ID is taken", ctx do
      id = {"Message-ID", "<taken-#{ctx.beta_domain}>"}
      inbox = {"To", "inbox@atlas.tuist.dev"}
      assert {:ok, %Event{}} = ingest_signed(ctx, [id, {"From", "ceo@#{ctx.beta_domain}"}, inbox])
      taken = insert_inbox_email!(%{raw_email: sign_email(ctx, [id, {"From", ctx.sender}, inbox])})

      raw = sign_email(ctx, [{"Message-ID", "<s-#{ctx.beta_domain}>"}, {"From", ctx.sender}, support_recipient()])
      first = insert_inbox_email!(%{raw_email: raw})
      assert {:ok, %{thread: thread}} = Inbox.process_inbound(first.id)
      thread |> Ecto.Changeset.change(account_id: ctx.beta.id) |> Repo.update!()
      copy = insert_inbox_email!(%{raw_email: raw})

      # Filed on Beta by an earlier attempt, before the sender moved to Acme.
      moved = [{"Message-ID", "<moved-#{ctx.beta_domain}>"}, {"From", ctx.sender}, inbox]
      assert {:ok, %Event{} = event} = ingest_signed(ctx, moved)
      event |> Ecto.Changeset.change(account_id: ctx.beta.id) |> Repo.update!()
      moved = insert_inbox_email!(%{raw_email: sign_email(ctx, moved)})

      reply = [{"In-Reply-To", "<s-#{ctx.beta_domain}>"}, {"From", ctx.sender}, support_recipient()]
      reply = insert_inbox_email!(%{raw_email: sign_email(ctx, reply)})

      previews = previews_by_id()
      assert %{result: "not_filed", reason: "message_id_taken"} = previews[taken.id]
      assert %{already_captured: true} = previews[copy.id]
      assert %{result: "timeline", already_captured: true} = previews[moved.id]
      assert previews[moved.id].account.id == ctx.beta.id
      assert %{already_captured: false} = previews[reply.id]
      assert previews[reply.id].account.id == ctx.beta.id

      stub(EmailEventAgent, :run, fn _email -> {:ok, %{status: "captured"}} end)
      assert {:ignored, :no_matching_account} = Inbox.process_inbound(taken.id)
      assert {:ok, %{thread: %{id: id}}} = Inbox.process_inbound(reply.id)
      assert id == thread.id
    end

    test "the preview reports mail that cannot be read instead of failing", ctx do
      row = insert_inbox_email!(%{raw_email: sign_email(ctx, [{"From", ctx.sender}])})
      stub(Dkim, :verified_domains, fn _raw -> raise ArgumentError, "private text" end)

      assert %{result: "crash", reason: "ArgumentError", subject: "Hi"} = previews_by_id()[row.id]
    end

    test "an outsider's first mail waits for a person, and accepting it lets later mail through", ctx do
      headers = [{"From", ctx.outsider}, {"To", "inbox@atlas.tuist.dev"}, {"Cc", ctx.sender}]
      raw = sign_email(ctx, headers)
      stub_permissive_agent(raw)
      {:ok, row} = Inbox.persist_inbound(raw)

      assert {:ignored, :unauthorized_sender} = Inbox.process_inbound(row.id)
      {entries, _meta} = Inbox.list_unverified_emails()
      entry = Enum.find(entries, &(&1.id == row.id))
      assert entry.reason == "unknown_sender"
      assert entry.account.id == ctx.acme.id

      {:ok, _row} = Inbox.accept_unverified_email(row.id, insert_user!([:"accounts:write"]))
      assert {:ok, %Event{} = event} = Inbox.process_inbound(row.id)
      assert event.account_id == ctx.acme.id
      assert contact_emails(ctx.acme) == Enum.sort([ctx.sender, ctx.outsider])

      later = sign_email(ctx, [{"From", ctx.outsider}, {"To", "inbox@atlas.tuist.dev"}])
      assert Inbox.sender_check(EmailParser.parse(later)) == :ok
    end

    test "staff mail with the inbox in Bcc is filed on the recipient's account", ctx do
      assert {:ok, %Event{} = event} = ingest_signed(ctx, [{"From", "staff@tuist.dev"}, {"To", ctx.sender}])
      assert event.account_id == ctx.acme.id
      assert contact_emails(ctx.acme) == [ctx.sender]
    end

    test "mail from a contact of two accounts is filed on the one it addresses", ctx do
      insert_contact!(ctx.beta, %{email: ctx.outsider})
      older = insert_contact!(ctx.acme, %{email: ctx.outsider})
      older |> Ecto.Changeset.change(inserted_at: NaiveDateTime.add(older.inserted_at, -60)) |> Repo.update!()

      for {account, domain} <- [{ctx.acme, ctx.acme.primary_domain}, {ctx.beta, ctx.beta_domain}] do
        headers = [{"From", ctx.outsider}, {"To", "buyer@#{domain}"}, {"Cc", "inbox@atlas.tuist.dev"}]
        assert {:ok, %Event{} = event} = ingest_signed(ctx, headers)
        assert event.account_id == account.id
        assert contact_emails(account) == Enum.sort([ctx.outsider, "buyer@#{domain}"])
        # The agent keeps updating people the account already has.
        assert Enum.all?(Inbox.list_account_contacts(account.id), &(&1.notes == "Seen."))
      end
    end

    test "a display name cannot stand in for the sender", ctx do
      stranger = "mallory@#{ctx.acme.primary_domain}"
      contact = "alice@mail#{ctx.beta_domain}"
      insert_contact!(ctx.beta, %{email: contact})
      stranger_at_provider = String.replace(contact, "alice", "mallory")

      for from <- [
            ~s("e\\" <#{contact}>, \\"" <#{stranger_at_provider}>),
            "(#{contact}) <#{stranger_at_provider}>",
            "(a (b) <#{contact}>) <#{stranger_at_provider}>",
            ~s(" <#{contact}>, <#{stranger_at_provider}>),
            # Must stay linear: a quadratic scan runs into the test timeout.
            String.duplicate("(", 100_000) <> "<#{contact}>, <#{stranger_at_provider}>"
          ] do
        email = EmailParser.parse(sign_email(ctx, [{"From", from}]))
        assert Inbox.sender_check(email) == {:error, "no_single_from"}
      end

      for from <- [~s("#{contact}" <#{stranger}>), "Mallory (Acme) <#{stranger}>", "Mallory :) <#{stranger}>", stranger] do
        assert Inbox.sender_check(EmailParser.parse(sign_email(ctx, [{"From", from}]))) == :ok
      end
    end

    test "the review page names the account accepting would use", ctx do
      insert_contact!(ctx.beta, %{email: "ceo@#{ctx.beta_domain}"})
      blocked = insert_account!(%{primary_domain: "blocked-#{ctx.beta_domain}"})
      blocked |> Ecto.Changeset.change(not_an_account_at: DateTime.utc_now(:second)) |> Repo.update!()

      # The sender's own account wins over a copied customer's contact, and an
      # address marked as not an account stops the filing.
      for {copied, account_id} <- [{"ceo@#{ctx.beta_domain}", ctx.acme.id}, {"x@#{blocked.primary_domain}", nil}] do
        raw = "From: #{ctx.sender}\nTo: inbox@atlas.tuist.dev\nCc: #{copied}\nSubject: Hi\n\nBody"
        {:ok, row} = Inbox.persist_inbound(raw)
        assert {:ignored, :unauthorized_sender} = Inbox.process_inbound(row.id)
        {entries, _meta} = Inbox.list_unverified_emails()
        entry = Enum.find(entries, &(&1.id == row.id))
        assert (entry.account && entry.account.id) == account_id
      end
    end

    test "accepted mail joins the account the page named without moving another customer's people", ctx do
      insert_contact!(ctx.beta, %{email: "ceo@#{ctx.beta_domain}"})
      headers = [{"From", ctx.outsider}, {"To", ctx.sender}, {"Cc", "ceo@#{ctx.beta_domain}, inbox@atlas.tuist.dev"}]
      raw = sign_email(ctx, headers)
      {:ok, row} = Inbox.persist_inbound(raw)
      assert {:ignored, :unauthorized_sender} = Inbox.process_inbound(row.id)
      {entries, _meta} = Inbox.list_unverified_emails()
      assert Enum.find(entries, &(&1.id == row.id)).account.id == ctx.beta.id
      {:ok, _row} = Inbox.accept_unverified_email(row.id, insert_user!([:"accounts:write"]))

      # The model names only the other customer when it looks for the account.
      stub_permissive_agent(raw, [ctx.sender])
      assert {:ok, %Event{} = event} = Inbox.process_inbound(row.id)
      assert event.account_id == ctx.beta.id
      assert contact_emails(ctx.beta) == Enum.sort(["ceo@#{ctx.beta_domain}", ctx.outsider])
      assert contact_emails(ctx.acme) == []
    end

    test "mail a person accepted adds the outside participants the page listed", ctx do
      raw = "Message-ID: <a@#{ctx.beta_domain}>\nFrom: #{ctx.sender}\nTo: #{ctx.outsider}\nSubject: Hi\n\nBody"
      {:ok, row} = Inbox.persist_inbound(raw)
      assert {:ignored, :unauthorized_sender} = Inbox.process_inbound(row.id)
      {:ok, _row} = Inbox.accept_unverified_email(row.id, insert_user!([:"accounts:write"]))

      stub_permissive_agent(raw)
      assert {:ok, %Event{} = event} = Inbox.process_inbound(row.id)
      assert event.account_id == ctx.acme.id
      assert contact_emails(ctx.acme) == Enum.sort([ctx.sender, ctx.outsider])
    end
  end

  # Backfill helper for reprocessing inbox_emails rows that landed in `failed`
  # before the agent shortcut / no-result fallback were in place. Only `failed`
  # rows are re-enqueued; `pending` rows can already have an in-flight Oban
  # job, and terminal rows (`processed`, `ignored`) short-circuit inside
  # process_inbound/1 anyway.
  describe "unverified inbox mail" do
    setup do
      account = insert_account!(%{primary_domain: "acme.example"})

      raw = """
      Message-ID: <unverified-#{System.unique_integer([:positive])}@acme.example>
      From: "Maya" <maya@acme.example>
      To: inbox@atlas.tuist.dev
      Cc: mallory@evil.example
      Reply-To: billing@attacker.example
      Subject: Renewal

      Hello.
      """

      {:ok, inbox_email} = Inbox.persist_inbound(raw)
      stub(Dkim, :verified_domains, fn _raw -> [] end)

      %{account: account, inbox_email: inbox_email}
    end

    test "is ignored with its reason and listed without reaching the agent", %{account: account, inbox_email: row} do
      reject(&EmailEventAgent.run/1)

      assert {:ignored, :unauthorized_sender} = Inbox.process_inbound(row.id)
      assert %{"sender_check" => "no_aligned_signature"} = Repo.get!(InboxEmail, row.id).outcome
      assert Inbox.list_account_contacts(account.id) == []

      {entries, _meta} = Inbox.list_unverified_emails()
      entry = Enum.find(entries, &(&1.id == row.id))
      assert entry.sender == "maya@acme.example"
      assert entry.subject == "Renewal"
      assert entry.reason == "no_aligned_signature"
      assert entry.account.id == account.id
      assert "mallory@evil.example" in entry.participants
      assert "billing@attacker.example" in entry.participants
    end

    test "staff with accounts:write can accept one, which processes it as before", %{inbox_email: row} do
      {:ignored, :unauthorized_sender} = Inbox.process_inbound(row.id)
      {entries, _meta} = Inbox.list_unverified_emails()
      entry_participants = Enum.find(entries, &(&1.id == row.id)).participants
      reader = insert_user!([:"accounts:read"])
      writer = insert_user!([:"accounts:write"])

      assert {:error, :unauthorized} = Inbox.accept_unverified_email(row.id, reader)
      assert {:ok, accepted} = Inbox.accept_unverified_email(row.id, writer)
      assert accepted.sender_accepted_by_id == writer.id
      assert_enqueued(worker: IngestEmail, args: %{"inbox_email_id" => row.id})
      assert {:error, :not_found} = Inbox.accept_unverified_email(row.id, writer)

      test_pid = self()

      stub(EmailEventAgent, :run, fn email ->
        send(test_pid, {:trusted, email.trusted_addresses})
        {:ok, %{status: "ignored", reason: "not_account"}}
      end)

      assert {:ignored, :not_account} = Inbox.process_inbound(row.id)
      assert_received {:trusted, trusted}
      assert "maya@acme.example" in trusted
      # Acceptance trusts exactly the participants the review page listed.
      assert Enum.sort(trusted) == Enum.sort(entry_participants)
      {entries, _meta} = Inbox.list_unverified_emails()
      refute Enum.any?(entries, &(&1.id == row.id))
    end

    test "verified mail is never listed and accepting it is refused", %{inbox_email: row} do
      stub(Dkim, :verified_domains, fn _raw -> ["acme.example"] end)
      stub(EmailEventAgent, :run, fn _email -> {:ok, %{status: "ignored", reason: "not_account"}} end)

      assert {:ignored, :not_account} = Inbox.process_inbound(row.id)
      {entries, _meta} = Inbox.list_unverified_emails()
      refute Enum.any?(entries, &(&1.id == row.id))
      assert {:error, :not_found} = Inbox.accept_unverified_email(row.id, insert_user!([:"accounts:write"]))
    end
  end

  describe "reenqueue_failed/0" do
    test "enqueues IngestEmail for every failed row and skips the rest" do
      failed_one = insert_inbox_email!(%{status: "failed", last_error: ":no_result_submitted"})
      failed_two = insert_inbox_email!(%{status: "failed", last_error: ":no_result_submitted"})
      _processed = insert_inbox_email!(%{status: "processed"})
      _ignored = insert_inbox_email!(%{status: "ignored"})
      _pending = insert_inbox_email!(%{status: "pending"})

      assert %{enqueued: 2} = Inbox.reenqueue_failed()

      assert_enqueued(worker: IngestEmail, args: %{"inbox_email_id" => failed_one.id})
      assert_enqueued(worker: IngestEmail, args: %{"inbox_email_id" => failed_two.id})
      assert Enum.count(all_enqueued(worker: IngestEmail)) == 2
    end

    test "returns zero and enqueues nothing when no rows are failed" do
      _processed = insert_inbox_email!(%{status: "processed"})

      assert %{enqueued: 0} = Inbox.reenqueue_failed()
      assert all_enqueued(worker: IngestEmail) == []
    end
  end

  defp previews_by_id do
    {previews, _meta} = Inbox.preview_unfinished_emails("pending", 1)
    Map.new(previews, &{&1.id, &1})
  end

  defp support_recipient, do: {"To", Atlas.Support.support_address()}

  defp contact_emails(account), do: account.id |> Inbox.list_account_contacts() |> Enum.map(& &1.email) |> Enum.sort()

  defp ingest_signed(ctx, headers) do
    raw = sign_email(ctx, headers)
    stub_permissive_agent(raw)
    Inbox.ingest_email(raw, envelope: %{"from" => "bounce@relay.example", "to" => "inbox@atlas.tuist.dev"})
  end

  # Signs every header with the domain of the address the message is from.
  defp sign_email(%{key: key}, headers) do
    {"From", from} = List.keyfind(headers, "From", 0)
    [domain] = Regex.run(~r/@([^\s@<>]+)>?\z/, from, capture: :all_but_first)
    headers = headers ++ [{"Subject", "Hi"}]
    names = Enum.map_join(headers, ":", fn {name, _value} -> String.downcase(name) end)
    body_hash = Base.encode64(:crypto.hash(:sha256, "Body\r\n"))
    tags = "v=1; a=rsa-sha256; c=relaxed/relaxed; d=#{domain}; s=test; h=#{names}; bh=#{body_hash}; b="
    signed = Enum.map_join(headers, fn {name, value} -> "#{String.downcase(name)}:#{value}\r\n" end)
    signature = Base.encode64(:public_key.sign(signed <> "dkim-signature:" <> tags, :sha256, key))

    Enum.map_join([{"DKIM-Signature", tags <> signature} | headers], fn {name, value} -> "#{name}: #{value}\r\n" end) <>
      "\r\nBody\r\n"
  end

  defp stub_permissive_agent(raw, routing_emails \\ nil) do
    stub(Runner, :fetch_config, fn -> {:ok, %{model: "test", api_key: "test"}} end)
    stub(Runner, :client_opts, fn _llm -> [] end)

    stub(Sessions, :run, fn _module, _prompt, opts ->
      tools = Map.new(opts[:tools], &{&1.name, &1.call})
      emails = raw |> EmailParser.parse(%{}) |> EmailParser.participant_emails()

      case tools["find_account"].(%{"emails" => routing_emails || emails}, %{assigns: %{}}) do
        {:ok, %{blocked: true}, _assigns} ->
          {:ok, %{status: "ignored", reason: "not_account"}}

        {:ok, %{account: %{id: id}}, assigns} ->
          for email <- emails do
            params = %{"account_id" => id, "email" => email, "full_name" => "Someone", "notes" => "Seen."}
            assert elem(tools["upsert_contact"].(params, %{assigns: assigns}), 0) == :ok
          end

          params = %{"account_id" => id, "title" => "Mail", "summary" => "Mail."}
          {:ok, event, _assigns} = tools["store_email_event"].(params, %{assigns: assigns})
          {:ok, Map.put(event, :status, "captured")}

        {:ok, %{found: false}} ->
          {:ok, %{status: "ignored", reason: "no_matching_account"}}
      end
    end)
  end

  defp parse_from(from) do
    EmailParser.parse("From: #{from}\nSubject: Test\n\nBody", %{})
  end

  defp sign(body, timestamp, secret) do
    "sha256=" <>
      (:crypto.mac(:hmac, :sha256, secret, [timestamp, ".", body]) |> Base.encode16(case: :lower))
  end

  defp insert_user!(scopes) do
    user =
      %User{}
      |> User.changeset(%{email: "staff-#{System.unique_integer([:positive])}@tuist.dev", name: "Staff"})
      |> Repo.insert!()

    AtlasWeb.ConnCase.assign_role_or_scopes(user, nil, scopes)
    user
  end

  defp insert_account!(attrs) do
    defaults = %{
      account_key: "account:#{System.unique_integer([:positive])}",
      name: "Acme",
      segment: :customer
    }

    %Account{}
    |> Account.changeset(Map.merge(defaults, attrs))
    |> Repo.insert!()
  end

  defp insert_contact!(account, attrs) do
    defaults = %{
      full_name: "Contact",
      email: "contact@example.com",
      account_id: account.id
    }

    %Contact{}
    |> Contact.changeset(Map.merge(defaults, attrs))
    |> Repo.insert!()
  end

  defp insert_inbox_email!(attrs) do
    defaults = %{
      raw_email: "From: sender@example.com\nSubject: Test\n\nBody",
      received_at: DateTime.utc_now() |> DateTime.truncate(:second)
    }

    row =
      defaults
      |> Map.merge(attrs)
      |> InboxEmail.create_changeset()
      |> Repo.insert!()

    status_attrs = Map.take(attrs, [:status, :last_error, :processed_at, :outcome])

    if status_attrs == %{} do
      row
    else
      row
      |> InboxEmail.status_changeset(status_attrs)
      |> Repo.update!()
    end
  end
end
