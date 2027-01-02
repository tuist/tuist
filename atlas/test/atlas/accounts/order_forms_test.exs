defmodule Atlas.Accounts.OrderFormsTest do
  use Atlas.DataCase, async: true

  alias Atlas.Accounts.Account
  alias Atlas.Accounts.Contact
  alias Atlas.Accounts.OrderForms
  alias Atlas.Accounts.Term
  alias Atlas.Documents
  alias Atlas.Documents.Document
  alias Atlas.Documents.DocumentPage

  describe "signed?/2" do
    @order "Order Form\nThe Customer orders from Tuist the Tuist Services."
    @buyer "CUSTOMER\nSignature:\nPrint name: Alex Smith\nPrint title: Director\nCompany: Example\nDate: 21 December 2026 | 10:20:30 GMT"
    @seller "Tuist GmbH\nDocusign Envelope ID: abc-123\nSignature:\nPrint name:\nTaylor Lee\nPrint title: CEO\nDate: 12/22/2026"

    @empty "CUSTOMER Signature: Print name: Print title: Company: Date:"
    test "a dated digital stamp belongs inside the customer block and still needs a seller" do
      doc = build_order_form_document(attributes: %{})
      stamp = "Digitally signed by Signature: Łucja Żuk 2026.07.29 13:06:49 +00:00"
      buyer = String.replace(@empty, "Signature:", stamp)
      assert OrderForms.signed?(doc, [%{content: @order <> " " <> buyer}, %{content: @seller}])

      for text <- [
            buyer,
            @empty <> " " <> @seller,
            @empty <> " " <> @seller <> " " <> stamp,
            String.replace(buyer, "Łucja Żuk", "Full Name") <> " " <> @seller,
            buyer <> " " <> @seller <> " Digital signature validation failed.",
            buyer <> " " <> @seller <> " The document was changed after signing.",
            String.replace(buyer, "07.29", "02.31") <> " " <> @seller
          ] do
        refute OrderForms.signed?(doc, [%{content: @order <> " " <> text}])
      end
    end

    test "a contract record must bind both signer IDs to the parties on the form" do
      doc = build_order_form_document(attributes: %{})

      text = """
      #{@order} Customer: Example Ltd Order No.: Example-12 Bill to name Example Ltd Email bills@example.org
      Contract ID: 00000000-0000-4000-8000-000000000000
      #{@empty} Tuist GmbH Signature: Print name: Print title: Date:
      Electronic Record of Contracts Summary of Contracts Title ID Inbound Contract (Tuist GmbH and Example)
      00000000-0000-4000-8000-000000000000 Contract signed by:
      Taylor Lee Signer ID: 00000000-0000-4000-8000-000000000001 Email: seller@tuist.dev Date / Time: Oct 17, 2026 at 8:45 AM UTC
      Alex Smith Signer ID: 00000000-0000-4000-8000-000000000002 Email: buyer@example.org Date / Time: Oct 19, 2026 at 4:49 PM UTC
      """

      assert OrderForms.signed?(doc, [%{content: text}])

      unlinked = String.replace(text, "Contract ID:", "Unrelated ID:")
      proof = %{"rendered_contract_id" => "00000000-0000-4000-8000-000000000000"}
      assert OrderForms.signed?(doc, [%{content: unlinked, metadata: proof}])
      refute OrderForms.signed?(doc, [%{content: unlinked, metadata: %{"rendered_contract_id" => "other"}}])

      refute OrderForms.signed?(doc, [
               %{content: String.replace(text, "Contract ID: 0", "Contract ID: 1"), metadata: proof}
             ])

      for {from, to} <- [
            {"Contract ID:", "Unrelated ID:"},
            {"Contract ID: 0", "Contract ID: 1"},
            {"buyer@example.org", "buyer@example.net"},
            {"000002", "000001"},
            {"and Example", "and Other"},
            {"Oct 19", "Oct 39"}
          ] do
        refute OrderForms.signed?(doc, [%{content: String.replace(text, from, to)}])
      end
    end

    test "a completed bundle needs the order ID, seller and a signing event for each recipient" do
      doc = build_order_form_document(attributes: %{})
      id = String.duplicate("a", 40)

      text = """
      #{@order} Order No.: Example-12 Doc ID: #{id}
      #{@empty} #{@seller} Doc ID: #{id}
      Order Form - MSA - SLA Example_Order_Form.docx and 2 others #{id} DD / MM / YYYY Signed
      09 / 10 / 2025 Sent for signature to Alex Smith (a@example.org) and Sam İpek (s@example.org) from admin@example.org
      09 / 10 / 2025 Signed by Alex Smith (a@example.org) 09:59:20 UTC+3
      09 / 10 / 2025 Signed by Sam İpek (s@example.org) 10:10:29 UTC+3
      09 / 10 / 2025 The document has been completed. 10:10:29 UTC+3
      """

      assert OrderForms.signed?(doc, [%{content: text}])

      for {from, to} <- [
            {"Signed by Sam", "Viewed by Sam"},
            {"example.org", "example.other.org"},
            {"The document",
             "Sent for signature to Pat Lee (p@example.org) from admin@example.org Viewed by Pat Lee (p@example.org) The document"},
            {"The document", "Viewed by Pat Lee (p@example.org) The document"},
            {"others a", "others b"},
            {"Example-12", "Other-12"},
            {"Taylor Lee", ""},
            {"completed", "sent"}
          ] do
        refute OrderForms.signed?(doc, [%{content: String.replace(text, from, to)}])
      end
    end

    test "a pilot with matching audit timestamps is signed but cannot trigger a paid import" do
      text = """
      ORDER FORM Example Ltd Registration Number: 123 Example Contact Person (name, email): Alex a@example.org
      Company legal name: Tuist GmbH Registration Number: 321 Services: Tuist Server POC Services Fees: Free
      Signatory: Alex Smith Signatory: Taylor Lee Email of signatory: a@example.org Email of signatory: t@tuist.dev Job title: CEO
      Timestamp: Monday, 27 July 2026 11:50 UTC Timestamp: Monday, 27 July 2026 11:56 UTC
      AUDIT TRAIL PAGE Tuist GmbH Document ID abcdef1234567890abcdef12 Filename Tuist GmbH + Example document.pdf What When Where Signed by Taylor Lee 27 Jul 2026 IP 192.0.2.1 t@tuist.dev 11:56 UTC
      Signed by Alex Smith 27 Jul 2026 IP 192.0.2.2 a@example.org 11:50 UTC Total: $500
      """

      doc = build_order_form_document(attributes: %{}, pages: [%DocumentPage{content: text}])
      assert OrderForms.signed?(doc)
      refute OrderForms.paid?(doc)

      for marker <- ["Signed by Alex", "t@tuist.dev 11:56", "27 Jul 2026 IP 192.0.2.2", "Example document.pdf"] do
        refute OrderForms.signed?(doc, [%{content: String.replace(text, marker, "")}])
      end
    end

    test "an unlabeled seller needs a certificate matching both signers on the form" do
      doc = build_order_form_document(attributes: %{})
      buyer = String.replace(@buyer, "21 December 2026 | 10:20:30 GMT", "2026-09-30 03:02 PM")
      seller = "Tuist GmbH\nSignature:\nTaylor Lee\nCEO\nDate: 2026-09-29 07:53 PM"

      entry = fn name, email, signature, day ->
        "#{name} Sent: 2026-09-29 05:52:51 PM (UTC)\n#{email} #{signature} Viewed: 2026-09-29 05:53:00 PM (UTC)\n" <>
          "Signer Signed: #{day} 05:53:48 PM (UTC)\nIP Address: 192.0.2.1 Device: Mac OS - Chrome 153.0.0.0\n"
      end

      certificate = fn entries ->
        "Signing Certificate\nSigner Events Signature Details\n#{entries}" <>
          "Signing certificate provided by:\nEnvelope ID: envelope_abcdef"
      end

      ours = entry.("Taylor Lee", "taylor@tuist.dev", "", "2026-09-29")
      theirs = entry.("alex", "alex@example.org", "Alex Smith", "2026-09-30")
      signed = fn seller, entries -> [%{content: Enum.join([@order, buyer, seller, certificate.(entries)], "\n")}] end
      assert OrderForms.signed?(doc, signed.(seller, ours <> theirs))
      refute OrderForms.signed?(doc, [%{content: Enum.join([@order, buyer, seller], "\n")}])

      for {seller, entries} <- [
            {seller, ours},
            {seller, ours <> String.replace(theirs, ~r/Signer Signed:.*\n/, "")},
            {seller, ours <> theirs <> "Jordan Kim Sent: 2026-09-29 05:52:51 PM (UTC) jordan@example.org\n"},
            {seller, ours <> entry.("sam", "sam@example.org", "Sam Jones", "2026-09-30")},
            {seller, ours <> entry.("alex", "alex@tuist.dev", "Alex Smith", "2026-09-30")},
            {seller, ours <> entry.("alex", "alex@example.org", "Alex Smith", "2026-10-02")},
            {String.replace(seller, "Taylor Lee", "Jordan Kim"), ours <> theirs},
            {String.replace(seller, "2026-09-29 07:53 PM", ""), ours <> theirs}
          ] do
        refute OrderForms.signed?(doc, signed.(seller, entries))
      end
    end

    test "finds both completed blocks across pages without classifier flags" do
      doc = build_order_form_document(attributes: %{})

      pages = [
        %{content: @order <> "\nTuist will share the draft with Customer for review."},
        %{content: @buyer},
        %{content: @seller}
      ]

      assert OrderForms.signed?(doc, pages)

      buyer = String.replace(@buyer, "21 December 2026", "November 21, 2026")
      seller = String.replace(@seller, "12/22/2026", "22.11.2026")
      assert OrderForms.signed?(doc, [%{content: Enum.join([@order, buyer, seller], "\n")}])
    end

    test "accepts localized and displaced dates, but not conflicting copies" do
      doc = build_order_form_document(attributes: %{})
      buyer = String.replace(@buyer, "21 December 2026", "02-IAN-2026")
      seller = String.replace(@seller, "Date: 12/22/2026", "24-Jun-26 | 2:36 PM AEST Date:")
      pair = Enum.join([@order, "Order No.: A-12", buyer, seller], "\n")
      assert OrderForms.signed?(doc, [%{content: pair}])
      regular = Enum.join([@order, "Order No.: A-12", @buyer, @seller], "\n")
      assert OrderForms.signed?(doc, [%{content: regular}, %{content: regular}])

      for other <- [pair, String.replace(regular, "A-12", "B-12"), String.replace(regular, "Taylor Lee", "Jordan Kim")] do
        refute OrderForms.signed?(doc, [%{content: regular}, %{content: other}])
      end
    end

    test "requires two populated columns on a supplier form" do
      doc = build_order_form_document(attributes: %{})

      text =
        "FORM OF ORDER / SERVICES Supplier: Tuist GmbH Order No.: A.1 By: By:\nAlex Smith    Taylor Lee\nName: Name: (Type or print) (Type or print) Title: Buyer Title: CEO November 3, 2026 Date: Date: November 4, 2026"

      assert OrderForms.signed?(doc, [%{content: text}])
      refute OrderForms.signed?(doc, [%{content: String.replace(text, "    ", " ")}])

      for missing <- ["Alex Smith", "November 4, 2026", "November 3, 2026", "Supplier: Tuist GmbH"] do
        refute OrderForms.signed?(doc, [%{content: String.replace(text, missing, "")}])
      end
    end

    test "metadata cannot complete missing, contradictory or unrelated signer evidence" do
      doc = build_order_form_document(attributes: %{"signed" => true, "signed_at" => "2026-06-10"})
      refute OrderForms.signed?(doc)

      for blocks <- [
            "This order shall be signed by both parties.",
            @buyer,
            @seller,
            @seller <> " Certificate Of Completion Envelope Id: abc-123 Status: Completed Signatures: 1",
            @buyer <> "\n" <> @buyer,
            @buyer <> "\n" <> String.replace(@seller, "Taylor Lee", "Alex Smith"),
            @buyer <> "\n" <> String.replace(@seller, "12/22/2026", "2099-01-01"),
            String.replace(@buyer, "Alex Smith", "") <> "\n" <> @seller,
            @buyer <> "\n" <> String.replace(@seller, "12/22/2026", ""),
            @buyer <> "\n" <> String.replace(@seller, "12/22/2026", "31/02/2026"),
            @buyer <> "\n" <> String.replace(@seller, "12/22/2026", "") <> "\nAnnex\nDate: 2026-12-01",
            @buyer <> "\n" <> @seller <> "\nSignature status: Pending"
          ] do
        refute OrderForms.signed?(doc, [%{content: @order <> "\n" <> blocks}]), blocks
      end
    end

    test "a purchase by Tuist is not a customer order even if fully executed" do
      doc = build_order_form_document(attributes: %{"signed" => true, "customer" => "Tuist GmbH"})
      blocks = Enum.join([@order, @buyer, @seller], "\n")
      refute OrderForms.signed?(doc, [%{content: blocks}])
      refute OrderForms.signed?(%{doc | attributes: %{}}, [%{content: "Customer: Tuist GmbH\n" <> blocks}])

      refute OrderForms.signed?(%{doc | attributes: %{}}, [
               %{content: "Service Order\nDate signed: 02.10.2026\nThis order form is fully executed by both parties."}
             ])
    end

    test "titles, boilerplate, a single signer and malformed dates do not establish execution" do
      for {title, attrs, body} <- [
            {"Signed Order Form 2026", %{}, ""},
            {"Unsigned order form", %{}, ""},
            {"Order form", %{}, "Accepted and agreed. Date signed: ______"},
            {"Order form", %{}, "Signed by buyer on 2026-06-10."},
            {"Order form", %{}, "Effective when fully executed by both parties."},
            {"Order form", %{}, "If this order form is fully executed by both parties, billing begins."},
            {"Order form", %{}, "This order form is fully executed by both parties only when signed."},
            {"Order form", %{"signed_at" => "pending"}, ""},
            {"Order form", %{"document_status" => "completed"}, ""}
          ] do
        doc = build_order_form_document(attributes: attrs, title: title)
        refute OrderForms.signed?(doc, [%{content: @order <> "\n" <> body}]), inspect({title, attrs, body})
      end
    end

    test "negative evidence wins over affirmative attributes and execution wording" do
      for {title, attrs} <- [
            {"Unsigned Order Form", %{"signed" => true}},
            {"Draft Order Form", %{"executed" => true}},
            {"Order Form", %{"signed" => false, "executed" => true}},
            {"Order Form", %{"executed" => "false", "signed_at" => "2026-06-10"}},
            {"Order Form", %{"signed" => true, "signature_status" => "partially_signed"}},
            {"Order Form", %{"signed" => true, "execution_status" => "pending"}},
            {"Order Form", %{"signed" => true, "document_status" => %{"state" => "pending"}}},
            {"Order Form", %{"signed" => true, "document_status" => "pending"}},
            {"Order Form", %{"signed" => true, "document_status" => "voided"}}
          ] do
        doc = build_order_form_document(attributes: attrs, title: title)

        refute OrderForms.signed?(doc, [%{content: @order <> "\nThis order form is fully executed by both parties."}]),
               inspect(attrs)
      end

      doc = build_order_form_document(attributes: %{"signed" => true})
      pages = [%{content: Enum.join([@order, @buyer, @seller], "\n")}] ++ List.duplicate(%{content: "Terms"}, 11)
      assert OrderForms.signed?(doc, pages)

      for marker <- [
            "Seller signature: ______",
            "DRAFT ORDER FORM",
            "Partially signed by buyer. Awaiting countersignature."
          ] do
        refute OrderForms.signed?(doc, pages ++ [%{content: marker}])
      end
    end

    test "detects signed via 'fully executed' in page body" do
      doc =
        build_order_form_document(
          attributes: %{"total" => "1000.00"},
          title: "Order Form 2026",
          pages: [
            %DocumentPage{page_number: 1, content: @order <> "\nThis Order Form is fully executed by both parties."}
          ]
        )

      assert OrderForms.signed?(doc)
    end

    test "does not falsely match a draft order form whose page body mentions 'signed order form'" do
      doc =
        build_order_form_document(
          attributes: %{"total" => "1000.00"},
          title: "Draft Order Form 2027",
          pages: [
            %DocumentPage{
              page_number: 1,
              content: "ORDER FORM\n\nThis signed order form template defines the annual subscription."
            }
          ]
        )

      refute OrderForms.signed?(doc)
    end

    test "skips documents that are not order forms at all" do
      doc =
        build_order_form_document(
          attributes: %{"signed" => true},
          title: "Master Services Agreement",
          document_type_name: "contract",
          original_filename: "msa.pdf",
          pages: [%DocumentPage{page_number: 1, content: "This is a master services agreement, fully executed."}]
        )

      refute OrderForms.signed?(doc)
    end

    test "accepts pages passed explicitly when not preloaded" do
      doc = build_order_form_document(attributes: %{}, title: "Order Form", pages: :not_loaded)

      pages = [
        %DocumentPage{page_number: 1, content: @order <> "\nThis order form has been fully executed by both parties."}
      ]

      assert OrderForms.signed?(doc, pages)
    end
  end

  describe "buyer corroboration" do
    @terms "Start Date 01-Jun-2026 Initial Term 12 months Net Total (excl. VAT) USD 4,200 Currency: USD"
    setup do
      term = %Term{
        source: "atlas",
        start_date: ~D[2026-06-01],
        end_date: ~D[2027-05-31],
        currency: "USD",
        total: Decimal.new(4200),
        inserted_at: ~N[2026-05-01 00:00:00]
      }

      account = %Account{name: "Example", primary_domain: "example.org", contract_id: "example-0626", terms: [term]}
      doc = %Document{inserted_at: ~N[2026-05-02 00:00:00], attributes: %{}}
      %{account: account, doc: doc, term: term}
    end

    test "a matching brand needs one prior term and independent order identity", %{
      account: account,
      doc: doc,
      term: term
    } do
      text =
        "Customer: Example Services Ltd Order No.: example-0626-1 This order form is entered into between Example Services Ltd and Tuist GmbH as of today. #{@terms}"

      doc = %{doc | pages: [%{content: text}]}
      assert OrderForms.for_account(doc, account)
      refute OrderForms.for_account(doc, %{account | contract_id: "example-0625"})

      for terms <- [
            [],
            [term, term],
            [%{term | inserted_at: doc.inserted_at}],
            [%{term | inserted_at: nil}],
            [%{term | currency: "EUR"}],
            [%{term | end_date: ~D[2027-06-01]}],
            [%{term | total: Decimal.new("4200.01")}]
          ] do
        refute OrderForms.for_account(doc, %{account | terms: terms})
      end

      for attrs <- [%{"total" => 500}, %{"currency" => "EUR"}, %{"start_date" => "2026-06-02"}] do
        refute OrderForms.for_account(%{doc | attributes: attrs}, account)
      end
    end

    test "an affiliate needs a known domain, matching header, contract and primary billing address", %{
      account: account,
      doc: doc
    } do
      account = %{account | legal_name: "Example Ltd", contacts: [%Contact{email: "known@partner.org"}]}

      text =
        "Customer: Partner Ltd Order No.: example-0626 This order form is entered into between Example Ltd and Tuist GmbH as of today. Bill details Email other@partner.org, Billing address: bills@example.org #{@terms}"

      doc = %{doc | pages: [%{content: text}]}
      assert OrderForms.for_account(doc, account)
      refute OrderForms.billing_matches?(doc, account.primary_domain)
      refute OrderForms.for_account(doc, %{account | contacts: []})

      for from <- ["Partner Ltd", "Example Ltd", "example-0626", "example.org", "partner.org"] do
        refute OrderForms.for_account(%{doc | pages: [%{content: String.replace(text, from, "other.org")}]}, account)
      end
    end
  end

  describe "commercial_attrs/2" do
    test "extracts currency, contract value, and renewal date from extracted attributes" do
      doc =
        build_order_form_document(
          pages: [%{content: "Net Total (excl. VAT) USD 16,200"}],
          attributes: %{
            "signed" => true,
            "currency" => "USD",
            "total_amount" => "16200.00",
            "start_date" => "2026-05-02",
            "end_date" => "2027-05-01"
          }
        )

      account = %Account{deal_stage: nil, poc_end_date: nil}

      attrs = OrderForms.commercial_attrs(doc, account)

      assert attrs.currency == "USD"
      assert Decimal.equal?(attrs.current_value, Decimal.new("16200"))
      assert attrs.next_renewal_date == ~D[2027-05-01]
      assert attrs.segment == :customer
      assert attrs.deal_stage == "closed_won"
      assert attrs.poc_end_date == ~D[2027-05-01]
    end

    test "fills blank deal_stage and poc_end_date but never overwrites curated values" do
      doc =
        build_order_form_document(
          pages: [%{content: "total fixed fee of EUR 1,000"}],
          attributes: %{
            "signed" => true,
            "currency" => "EUR",
            "total" => "1000",
            "end_date" => "2027-05-01"
          }
        )

      account = %Account{deal_stage: "negotiation", poc_end_date: ~D[2026-08-15]}

      attrs = OrderForms.commercial_attrs(doc, account)

      assert attrs.segment == :customer
      assert attrs.currency == "EUR"
      refute Map.has_key?(attrs, :deal_stage)
      refute Map.has_key?(attrs, :poc_end_date)
    end

    test "free, conflicting and unknown prices never create a win or renewal" do
      for price <- [
            "",
            "Net Total (excl. VAT) 0€",
            "Total: $100 Pilot Program - No Charge",
            "Total: 0 Total: 100",
            "Seats total: 100",
            "List price total: $100",
            "POC is free.\nTotal: USD 100",
            "Net Total (excl. VAT) USD 100\nAmount due: $0.00"
          ] do
        doc =
          build_order_form_document(
            attributes: %{"total" => 100, "end_date" => "2027-01-01"},
            pages: [%{content: price}]
          )

        assert OrderForms.commercial_attrs(doc) == %{}
      end
    end
  end

  describe "billing_email/2" do
    test "extracts billing email from structured attributes" do
      doc =
        build_order_form_document(
          attributes: %{
            "billing_details" => %{
              "email" => "Accounts@SafetyCulture.IO"
            }
          }
        )

      assert OrderForms.billing_email(doc) == "accounts@safetyculture.io"
    end

    test "extracts billing email from the billing section instead of the sales contact" do
      doc =
        build_order_form_document(
          attributes: %{},
          pages: [
            %DocumentPage{
              page_number: 1,
              content: """
              Order Details
              Sales Contact               Pedro Pinera
              Email                       pedro@tuist.dev

              Customer Details
              Bill Details
              Company                     SafetyCulture Pty Ltd
              Sold to Name                SafetyCulture Pty Ltd
              Bill to Name                SafetyCulture
              Email                       accounts@safetyculture.io
              Phone                       NA
              """
            }
          ]
        )

      assert OrderForms.billing_email(doc) == "accounts@safetyculture.io"
    end
  end

  describe "billing_address/2" do
    test "extracts billing address from structured attributes" do
      doc =
        build_order_form_document(
          attributes: %{
            "billing_details" => %{
              "address" => %{
                "street" => "72 Foveaux Street",
                "city" => "Surry Hills",
                "zip" => "2010",
                "country" => "Australia"
              }
            }
          }
        )

      assert OrderForms.billing_address(doc) == %{
               line1: "72 Foveaux Street",
               city: "Surry Hills",
               postal_code: "2010",
               country: "AU"
             }
    end

    test "extracts billing address from the billing section" do
      doc =
        build_order_form_document(
          attributes: %{},
          pages: [
            %DocumentPage{
              page_number: 1,
              content: """
              Order Details
              Sales Contact               Pedro Pinera
              Email                       pedro@tuist.dev

              Customer Details
              Bill Details
              Company                     SafetyCulture Pty Ltd
              Email                       accounts@safetyculture.io
              Address                     72 Foveaux Street
              City                        Surry Hills
              ZIP/Postal Code             2010
              Country                     Australia
              """
            }
          ]
        )

      assert OrderForms.billing_address(doc) == %{
               line1: "72 Foveaux Street",
               city: "Surry Hills",
               postal_code: "2010",
               country: "AU"
             }
    end
  end

  defp build_order_form_document(opts) do
    document_type = %Documents.DocumentType{
      id: Ecto.UUID.generate(),
      name: Keyword.get(opts, :document_type_name, "order_form")
    }

    %Document{
      id: Ecto.UUID.generate(),
      title: Keyword.get(opts, :title, "Order Form"),
      original_filename: Keyword.get(opts, :original_filename, "order-form.pdf"),
      attributes: Keyword.fetch!(opts, :attributes),
      document_type: document_type,
      tags: [],
      pages: Keyword.get(opts, :pages, [])
    }
  end
end
