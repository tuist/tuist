defmodule Atlas.Accounts.OrderForms do
  @moduledoc """
  Order-form detection and account-field extraction.

  A signed, paid order form is the source of truth for an account's commercial
  details (currency, contract value, renewal date). This module owns:

    * `signed?/1` — recognizing a document as an executed order form, used by
      both the draft-invoice pipeline and the document-ingest hook.
    * `commercial_attrs/1` — projecting the extracted attributes from a signed
      order form onto an account update map.

  Authoritative fields (`currency`, `current_value`, `next_renewal_date`,
  `segment`) overwrite whatever the account currently holds. Softer fields
  (`deal_stage`, `poc_end_date`) fill blanks only so a hand-curated stage note
  is not clobbered by a freshly uploaded contract.
  """

  alias Atlas.Accounts.Account
  alias Atlas.Accounts.Amounts
  alias Atlas.Documents.Document
  alias Atlas.Documents.DocumentPage
  alias Atlas.Repo

  @amount_keys ~w(invoice_amount total_amount total amount annual_amount annual_subscription subscription_amount subscription_total contract_value order_total)
  @billing_address_context_paths [
    ["billing"],
    ["billing_details"],
    ["bill_details"],
    ["bill_to"],
    ["customer_details"],
    ["invoice"],
    []
  ]
  @billing_email_paths [
    ["billing", "email"],
    ["billing_details", "email"],
    ["bill_details", "email"],
    ["bill_to", "email"],
    ["customer_details", "email"],
    ["invoice", "email"],
    ["billing_email"],
    ["bill_to_email"],
    ["invoice_email"]
  ]
  @billing_section_pattern ~r/\b(?:bill\s+details|billing\s+details|bill\s+to|payment\s+details|invoice\s+details|customer\s+details)\b(.{0,1800})/is
  @email_pattern ~r/[A-Z0-9.!#$%&'*+\/=?^_`{|}~-]+@[A-Z0-9-]+(?:\.[A-Z0-9-]+)+/i
  @country_codes %{
    "australia" => "AU",
    "austria" => "AT",
    "belgium" => "BE",
    "canada" => "CA",
    "denmark" => "DK",
    "finland" => "FI",
    "france" => "FR",
    "germany" => "DE",
    "ireland" => "IE",
    "italy" => "IT",
    "netherlands" => "NL",
    "norway" => "NO",
    "spain" => "ES",
    "sweden" => "SE",
    "switzerland" => "CH",
    "united kingdom" => "GB",
    "uk" => "GB",
    "united states" => "US",
    "united states of america" => "US",
    "usa" => "US"
  }
  @address_label_patterns %{
    line1: ~r/(?:^|\n)\s*Address\s+(?<value>[^\n]+)/i,
    city: ~r/(?:^|\n)\s*City\s+(?<value>[^\n]+)/i,
    state: ~r/(?:^|\n)\s*(?:State|Province|Region)\s+(?<value>[^\n]+)/i,
    postal_code: ~r/(?:^|\n)\s*(?:ZIP\/Postal Code|Zip Code|Postal Code|ZIP|Postal)\s+(?<value>[^\n]+)/i,
    country: ~r/(?:^|\n)\s*Country\s+(?<value>[^\n]+)/i
  }
  @currency_keys ~w(invoice_currency amount_currency currency)
  @period_end_keys ~w(period_end service_period_end end_date renewal_date)
  @execution_fields ~w(signed executed signature_status execution_status document_status)

  @doc """
  Checks execution evidence for account imports and draft invoices. Extracted
  fields and document text are not an independent signer verification service.

  Pages may be passed explicitly when the document was processed in-flight
  and its `pages` association is not yet preloaded; otherwise the function
  reads the document's preloaded pages.
  """
  def signed?(%Document{} = document, pages \\ nil) do
    identity = context_text(document)
    context = identity <> " " <> normalize_text(document.summary || "")
    pages = pages || document.pages
    body = pages_text(pages)
    text = body |> String.downcase() |> String.replace(~r/\s+/u, " ")
    attrs = document.attributes || %{}

    order_form?(identity, body) and
      sales_order?(text, attrs) and
      not incomplete?(context, body, attrs) and
      length(order_numbers(text)) <= 1 and length(envelopes(text)) <= 1 and
      execution_evidence?(text, body, pages)
  end

  defp order_form?(identity, body) do
    identity =~ ~r/\border form\b/ or body =~ ~r/^\s*order form\b|\bform of order\s*\//im
  end

  defp order_numbers(text), do: identifiers(text, ~r/\border no\.:\s*([a-z0-9][a-z0-9.-]*)/)
  @envelope ~r/docusign envelope id:[\s\x00-\x1f]*([a-f0-9-]{36})\b/
  defp envelopes(text), do: identifiers(text, @envelope)

  defp identifiers(text, pattern) do
    pattern |> Regex.scan(text, capture: :all_but_first) |> List.flatten() |> Enum.uniq()
  end

  def agreement_key(document) do
    text = document.pages |> pages_text() |> String.downcase() |> String.replace(~r/\s+/u, " ")
    identity = List.first(order_numbers(text)) || List.first(envelopes(text)) || document.checksum_sha256 || document.id
    :sha256 |> :crypto.hash(identity) |> Base.encode16(case: :lower)
  end

  # A document link is not buyer evidence. Prefer the billing block over a
  # display name, and never use the seller's email or an arbitrary mention.
  @bundle ~r/order form - msa - sla ([a-z0-9-]+)_order_form\.docx and 2 others ([a-f0-9]{40}) dd \/ mm \/ yyyy signed (.+)$/u
  @buyer_email ~r/\b(?:bill to name|bill details|billing details)\b[^@]{0,480}?\bemail:?\s+[^@\s]+@([a-z0-9.-]+[a-z0-9])\b/u
  @buyer_name ~r/\bcustomer:\s*([^\r\n]{1,160}?)(?=\s+order no\.:|\r?$)/mu
  def for_account(%Document{} = document, %Account{} = account) do
    raw = document.pages |> pages_text() |> String.downcase()
    text = String.replace(raw, ~r/\s+/u, " ")
    domain = String.downcase(account.primary_domain || "")
    domains = identifiers(text, @buyer_email)

    cond do
      matches_domain?(domain, "tuist.dev") ->
        nil

      billing_matches?(document, domain) and Enum.all?(domains, &matches_domain?(&1, domain)) and
          identified_buyer?(account, raw, text, domain, domains) ->
        document

      text =~ @bundle or domain == "" ->
        nil

      true ->
        corroborated_order(document, account, text, domains)
    end
  end

  def billing_matches?(document, domain) do
    case billing_email(document) do
      nil -> true
      email -> matches_domain?(List.last(String.split(email, "@")), String.downcase(domain || ""))
    end
  end

  defp matches_domain?(email_domain, domain) do
    domain != "" and (email_domain == domain or String.ends_with?(email_domain, "." <> domain))
  end

  defp identified_buyer?(account, raw, text, domain, domains) do
    cond do
      text =~ @bundle ->
        [domain] == identifiers(text, ~r/\bsigned by [^()]{1,120}\([^@()\s]+@([a-z0-9.-]+)\)/u)

      domains != [] ->
        true

      true ->
        names = for name <- [account.name, account.legal_name], not blank?(name), do: String.downcase(name)

        case identifiers(raw, @buyer_name) do
          [buyer] -> String.trim(buyer) in names
          [] -> supplier_buyer?(text, names)
          _ -> false
        end
    end
  end

  defp supplier_buyer?(text, names) do
    with true <- text =~ "form of order /",
         [_, left, right] <- Regex.run(~r/date of order\. ([^:]{1,120}) tuist gmbh ([^:]{1,120}) by: by:/u, text) do
      (left <> " " <> right) in names
    else
      _ -> false
    end
  end

  defp sales_order?(body, attrs) do
    buyers = Enum.map(~w(customer buyer client), &nested(attrs, &1))

    not Enum.any?(buyers, &(normalize_text(&1) =~ ~r/\btuist\b/)) and
      not (body =~ ~r/\b(?:customer|buyer|client)\s*:\s*tuist\b/) and
      (body =~
         ~r/\b(?:customer orders from tuist|renew the tuist services|supplier: tuist gmbh|tuist(?: gmbh)? (?:is the provider|provides|shall provide))\b/ or
         pilot?(body))
  end

  defp pilot?(text),
    do:
      text =~
        ~r/^\s*order form .{1,500}company legal name: tuist gmbh .{1,500}services: tuist server poc services fees: free\b/u

  # PDF text omits signature images. Parse the paired printed names and dates,
  # keeping each date inside its own block even across page headers.
  defp execution_evidence?(body, raw, pages) do
    text =
      body
      |> String.replace(~r/docusign envelope id:[\s\x00-\x1f]*[\da-f-]+ */, "")
      |> String.replace(~r/[\x00-\x1f ]{12,}(?=signature:|print title:)/, " ")

    case Regex.split(~r/\b(?:customer(?: digitally signed by)?|tuist gmbh)\s+signature\s*:/, text,
           include_captures: true
         ) do
      [_] ->
        not (body =~ ~r/\bsignature\s*:/i) and
          (parallel_signatures?(text, raw) or (pilot?(text) and audited_signatories?(text)) or
             body =~
               ~r/(?:^|[.!?])\s*this order form (?:is|has been) fully executed by (?:both|all) parties(?:\.|\s*$)/i)

      [prefix | blocks] ->
        prefix =~ ~r/\border form\b/ and (valid_pairs?(blocks, body) or recorded_execution?(prefix, blocks, pages))
    end
  end

  # Only substitute an attached record for the blank fields of one order.
  @blank_buyer " print name: print title: company: date: "
  defp recorded_execution?(prefix, ["customer signature:", @blank_buyer, "tuist gmbh signature:", seller], pages) do
    case order_numbers(prefix) do
      [order] -> contract_record?(prefix, seller, pages) or completed_bundle?(prefix, order, seller)
      _ -> false
    end
  end

  defp recorded_execution?(_, _, _), do: false

  @contract ~r/^ print name: print title: date: electronic record of contracts .{1,300}?title id inbound contract \(tuist gmbh and ([a-z0-9-]+)\) ([a-f0-9-]{36}) contract signed by: /u
  @record_entry ~r/signer id: ([a-f0-9-]{36}) email: [^@\s]+@([a-z0-9.-]+) date \/ time: ([a-z]+ \d{1,2}, \d{4}) at \d{1,2}:\d\d [ap]m utc\b/
  defp contract_record?(prefix, seller, pages) do
    with [_, buyer, id] <- Regex.run(@contract, seller),
         true <- linked_record?(prefix, id, pages),
         [_, _] <- Regex.scan(~r/signer id:/, seller),
         [[_, a, "tuist.dev", first], [_, b, domain, second]] <- Regex.scan(@record_entry, seller) do
      a != b and domain != "tuist.dev" and String.starts_with?(domain, buyer <> ".") and
        prefix =~ ~r/\bcustomer: #{Regex.escape(buyer)}\b/ and
        prefix =~ ~r/\bbill to name [^:]{1,120} email \S+@#{Regex.escape(domain)}\b(?![.-])/ and
        valid_date?(first) and valid_date?(second)
    else
      _ -> false
    end
  end

  defp linked_record?(prefix, id, pages) do
    case identifiers(prefix, ~r/\bcontract id: (\S+)/) do
      [^id] -> true
      [] -> match?(%{metadata: %{"rendered_contract_id" => ^id}}, List.last(pages))
      _ -> false
    end
  end

  @doc_id ~r/\bdoc id: ([a-f0-9]{40})\b/
  @recipient ~r/\(([^@\s()]+@[a-z0-9.-]+)\)/
  @signed_event ~r/(\d\d \/ \d\d \/ \d{4}) signed by [\p{L}\p{M} .’'-]{2,120} \(([^@\s()]+@[a-z0-9.-]+)\) \d\d:\d\d:\d\d utc/iu
  defp completed_bundle?(prefix, order, seller) do
    with %{} <- signer(seller),
         [id] <- identifiers(prefix, @doc_id),
         [^id] <- identifiers(seller, @doc_id),
         [[_, buyer, ^id, log]] <- Regex.scan(@bundle, seller),
         true <- String.starts_with?(order, buyer <> "-"),
         [_] <- Regex.scan(~r/\bsent for signature to\b/, log),
         [_, recipients] <- Regex.run(~r/^\d\d \/ \d\d \/ \d{4} sent for signature to (.{1,400}?) from /u, log),
         [[_, first], [_, second]] <- Regex.scan(@recipient, recipients),
         [_, domain] <- String.split(first, "@"),
         [_, ^domain] <- String.split(second, "@"),
         [^buyer, suffix] when byte_size(suffix) >= 2 <- String.split(domain, "."),
         [[_, left, ^first], [_, right, ^second]] <- Regex.scan(@signed_event, log) do
      first != second and buyer != "tuist" and
        Enum.sort(identifiers(log, @recipient)) == Enum.sort([first, second]) and
        Enum.all?([left, right], &valid_date?(String.replace(&1, " ", ""))) and
        log =~ ~r/the document has been completed\. \d\d:\d\d:\d\d utc[+\d:]*\s*$/
    else
      _ -> false
    end
  end

  @signatories ~r/signatory: ([\p{L} .’'-]+) signatory: ([\p{L} .’'-]+) email of signatory: (\S+@([a-z0-9.-]+)) email of signatory: (\S+@tuist\.dev) job title:/u
  @timestamp ~r/timestamp: [a-z]+, (\d{1,2} [a-z]+ \d{4}) (\d\d:\d\d) utc/
  @audit_entry ~r/signed by ([\p{L} .’'-]+) (\d{1,2} [a-z]+ \d{4}) ip [\d.:a-f]+ (\S+@\S+) (\d\d:\d\d) utc/u
  defp audited_signatories?(text) do
    with [form, trail] <- String.split(text, "audit trail page"),
         [_, company] <-
           Regex.run(
             ~r/^ tuist gmbh document id [a-f0-9]{24} filename tuist gmbh \+ ([a-z0-9-]+) document\.pdf what when where /,
             trail
           ),
         [[_, buyer, seller, external, domain, internal]] <- Regex.scan(@signatories, form),
         [[_, d1, t1], [_, d2, t2]] <- Regex.scan(@timestamp, form),
         [[_, ^seller, date2, ^internal, ^t2], [_, ^buyer, date1, ^external, ^t1]] <- Regex.scan(@audit_entry, trail) do
      buyer != seller and domain != "tuist.dev" and String.starts_with?(domain, company <> ".") and
        form =~ ~r/^[^:]{1,160}:.{1,300}contact person \(name, email\): [^:]{1,120}@#{Regex.escape(domain)} /u and
        same_day?(d1, date1) and same_day?(d2, date2)
    else
      _ -> false
    end
  end

  defp same_day?(long, short) do
    valid_date?(long) and String.replace(long, ~r/ ([a-z]{3})[a-z]* /, " \\1 ") == short
  end

  defp valid_pairs?(blocks, body) do
    pairs = blocks |> Enum.chunk_every(4) |> Enum.map(&signature_pair/1) |> Enum.uniq()

    case pairs do
      [{%{name: buyer}, %{name: seller}}] -> buyer != seller and (length(blocks) == 4 or order_numbers(body) != [])
      [nil] -> certified_pair?(blocks)
      _ -> false
    end
  end

  # An unlabeled Tuist signer counts only when the attached certificate shows
  # exactly two signers, both matching the names and dates on the form.
  @unlabeled ~r/^ ([\p{L}.’'-]+(?: [\p{L}.’'-]+){1,5}) ceo date: (\d{4}-\d\d-\d\d)\b/u
  @certificate ~r/\bsigning certificate signer events signature details (.+?) signing certificate provided by: envelope id: envelope_[a-z]+\s*$/u
  @certified ~r/([\p{L} .’'-]{2,120}) sent: \S+ \S+ [ap]m \(utc\) \S+@([a-z0-9.-]+) (?:([\p{L} .’'-]{2,120}) )?viewed: \S+ \S+ [ap]m \(utc\) signer signed: (\d{4}-\d\d-\d\d) \S+ [ap]m \(utc\)/u
  defp certified_pair?(["customer signature:", buyer, "tuist gmbh signature:", seller]) do
    with %{} = first <- signer(buyer),
         [_, name, date] when name != first.name <- Regex.run(@unlabeled, seller),
         true <- valid_date?(date),
         [_, log] <- Regex.run(@certificate, seller),
         [_, _] <- Regex.scan(~r/\bsent: /, log),
         [_, _] = entries <- Regex.scan(@certified, log, capture: :all_but_first),
         {[internal], [external]} <- Enum.split_with(entries, &(Enum.at(&1, 1) == "tuist.dev")) do
      certified?(internal, name, date) and certified?(external, first.name, first.date)
    else
      _ -> false
    end
  end

  defp certified_pair?(_), do: false

  # The form prints local time and the certificate UTC, so the day can differ by one.
  defp certified?([sender, _, signature, signed], name, date) do
    with true <- name in [String.trim(sender), String.trim(signature)],
         {:ok, signed} <- Date.from_iso8601(signed),
         {:ok, printed} <- Date.from_iso8601(date) do
      abs(Date.diff(signed, printed)) <= 1
    else
      _ -> false
    end
  end

  @placeholders ["tbd", "pending", "name", "full name", "not signed", "sign here", "your name"]
  defp signature_pair(["customer digitally signed by signature:", buyer, "tuist gmbh signature:", seller]) do
    with [_, name, date] <-
           Regex.run(
             ~r/^ ([\p{L}.’'-]+(?: [\p{L}.’'-]+){1,6}) (\d{4}\.\d\d\.\d\d) \d\d:\d\d:\d\d [+-]\d\d:\d\d print name: print title: company: date: $/u,
             buyer
           ),
         false <- name in @placeholders,
         true <- valid_date?(date),
         %{} = second <- signer(seller) do
      {%{name: name, date: date}, second}
    end
  end

  defp signature_pair(["customer" <> _, buyer, "tuist gmbh" <> _, seller]) do
    with %{} = first <- signer(buyer), %{} = second <- signer(seller), do: {first, second}
  end

  defp signature_pair(_), do: nil

  # Preserve the column gap. A single long name is not two signers.
  @columns ~r/\bby:\h+by:\s+([\p{L}.’'-]+(?: [\p{L}.’'-]+){1,5})\h{2,}([\p{L}.’'-]+(?: [\p{L}.’'-]+){1,5})\s+name:\h+name:/iu
  @parallel ~r/name: name: \(type or print\) \(type or print\) title: [^:]{1,80} title: [^:]{1,80}? ([a-z]+ \d{1,2}, \d{4}) date: date: ([a-z]+ \d{1,2}, \d{4})\b/u
  defp parallel_signatures?(text, raw) do
    with true <- text =~ "form of order /" and text =~ "supplier: tuist gmbh",
         [[_, first, second]] <- Regex.scan(@columns, raw),
         [[_, left, right]] <- Regex.scan(@parallel, text) do
      String.downcase(first) != String.downcase(second) and valid_date?(left) and valid_date?(right)
    else
      _ -> false
    end
  end

  @date ~r/^(\d{1,4}|[a-z]+)[.\/ -](\d{1,2}|[a-z]+),?[.\/ -](\d{2,4})\b/
  @signer ~r/^.{0,160}?\bprint name:\s*([\p{L} .’'-]{2,120}?)\s+print title:[^:]{0,160}(?:company:[^:]{0,160})?date:\s*/u
  defp signer(block) do
    block =
      block
      |> String.replace(~r/(\d{1,2}-[a-z]{3}-\d{2}) \| \d{1,2}:\d{2} [ap]m [a-z]+ date:\s*$/, "date: \\1")
      |> String.replace(~r/(date: \d{1,2})\. m[äa]rz (\d{4})\b/u, "\\1 march \\2")

    with [fields, name] <- Regex.run(@signer, block),
         name = String.trim(name),
         true <- name =~ ~r/\p{L}{2}/u,
         false <- name in @placeholders,
         [date | _] <- Regex.run(@date, String.replace_prefix(block, fields, "")),
         true <- valid_date?(date) do
      %{name: name, date: date}
    else
      _ -> nil
    end
  end

  @months ~w(january february march april may june july august september october november december)
          |> Enum.with_index(1)
          |> Enum.flat_map(fn {month, n} -> [{month, to_string(n)}, {String.slice(month, 0, 3), to_string(n)}] end)
          |> Map.new()
          |> Map.put("ian", "1")
  defp valid_date?(text) do
    case Regex.run(@date, text, capture: :all_but_first) do
      [day, month, <<year::binary-size(2)>>] when is_map_key(@months, month) ->
        calendar_date?("20" <> year, month, day)

      [<<year::binary-size(4)>>, month, day] when byte_size(day) <= 2 ->
        calendar_date?(year, month, day)

      [a, b, <<year::binary-size(4)>>] ->
        calendar_date?(year, b, a) or calendar_date?(year, a, b)

      _ ->
        false
    end
  end

  defp calendar_date?(year, month, day) do
    month = Map.get(@months, month, month)

    case parse_date("#{year}-#{String.pad_leading(month, 2, "0")}-#{String.pad_leading(day, 2, "0")}") do
      nil -> false
      date -> not Date.after?(date, Date.utc_today())
    end
  end

  # A positive classifier field must not override a conflicting source or status.
  @incomplete_patterns [
    ~r/\b(?:invalid signature|signature (?:is )?invalid|signature (?:verification|validation) failed|(?:changed|modified|altered) after signing)\b/,
    ~r/\b(?:unsigned|unexecuted|draft order form|order form (?:draft|template)|draft for review)\b/,
    ~r/\b(?:partially|not(?: yet)?(?: fully)?) (?:signed|executed)\b/,
    ~r/\b(?:awaiting|pending) (?:a |the )?(?:counter)?signatures?\b/,
    ~r/\b(?:signed by (?:the )?(?:buyer|seller|customer) only|(?:counter)?signature pending)\b/
  ]
  defp incomplete?(context, body, attrs) do
    text = context <> " " <> normalize_text(body)

    context =~ ~r/\b(?:draft|template|void|voided|cancelled|canceled|declined)\b/ or
      body =~
        ~r/^\s*(?:(?:document |signature |envelope )?status:\s*)?(?:draft|template|void|voided|cancelled|canceled|declined|pending)\s*$/im or
      Enum.any?(@incomplete_patterns, &(text =~ &1)) or
      body =~ ~r/\b(?:signature|date signed|signed by)\s*:?\s*_{2,}/i or
      Enum.any?(@execution_fields, fn key ->
        value = nested(attrs, key)
        not blank?(value) and not affirmative?(key, value)
      end)
  end

  defp affirmative?(key, value) when key in ["signed", "executed"],
    do: value == true or (is_binary(value) and normalize_text(value) in ~w(true yes signed executed))

  defp affirmative?(key, value) when is_binary(value) do
    status = normalize_text(value)

    status in ["signed", "executed", "fully executed"] or
      (key != "document_status" and status in ~w(complete completed))
  end

  defp affirmative?(_, _), do: false

  @price ~r/(?:\b(?:net total\s*\(excl\. vat\)\s*:?|total fixed fee of)\s*(?:(?:usd|eur|gbp|[$€£])\s*)?|^\h*(?:order )?total:\s*(?:usd|eur|gbp|[$€£])\s*)(\d[\d.,]*)/imu
  @free ~r/\b(?:pilot program\s*[-–:]\s*no charge|free pilot|no[- ]charge pilot|fees:\s*free|(?:poc|pilot|proof of concept)\s+(?:is free|at no cost))\b/iu
  @zero_due ~r/\b(?:amount due|total due|total payable|order total|total):\s*(?:(?:usd|eur|gbp|[$€£])\s*)?0+(?:[.,]0+)?\b(?![.,]\d)/iu
  def paid?(document) do
    text = pages_text(document.pages)
    totals = identifiers(text, @price)

    match?([_], totals) and hd(totals) =~ ~r/[1-9]/ and
      not (text =~ @free or text =~ @zero_due) and
      Enum.all?(@amount_keys, fn key ->
        value = nested(document.attributes, key)
        blank?(value) or positive?(to_decimal(value))
      end)
  end

  defp positive?(nil), do: false
  defp positive?(amount), do: Decimal.gt?(amount, 0)

  # Use the same page evidence that qualified the order, never a nearby
  # number in the summary, fee schedule or seat count.
  def price_label(document) do
    Regex.scan(@price, pages_text(document.pages), capture: :first)
    |> Enum.map(fn [label] -> label |> String.trim() |> String.replace(~r/\s+/u, " ") end)
    |> Enum.uniq()
    |> case do
      [label] -> label
      _ -> nil
    end
  end

  # A three-digit fraction can be a thousands group or a precision error.
  # Only accept the grouped reading when the order spells it out independently.
  def for_invoice(document, account) do
    text = pages_text(document.pages)

    with true <- paid?(document), [amount] <- identifiers(text, @price) do
      cond do
        amount =~ ~r/^(?:\d+|[1-9]\d{0,2}(?:,\d{3})+)(?:\.\d{1,2})?$/ -> {:ok, document}
        amount =~ ~r/^[1-9]\d{0,2}(?:\.\d{3})+$/ -> grouped_invoice(document, account, text, amount)
        true -> {:error, :missing_invoice_amount}
      end
    else
      _ -> {:error, :missing_invoice_amount}
    end
  end

  defp grouped_invoice(document, account, raw, amount) do
    text = raw |> String.downcase() |> String.replace(~r/\s+/u, " ")
    total = Decimal.new(String.replace(amount, ".", ""))
    annual = String.replace(amount, ".", ",")

    with [unit] <- identifiers(text, ~r/\bcomponent amount \((\w+)\)/),
         [declared] <- identifiers(text, ~r/\bcurrency: (\w+)/),
         ["12"] <- identifiers(text, ~r/\binitial term (\d+) months\b/),
         [net] <- identifiers(String.downcase(raw), ~r/\bnet total \(excl\. vat\)\h+([^\r\n]+?)\h*$/mu),
         [fee] <- identifiers(text, ~r/\(([^()]{1,32}) annually, paid yearly\)/u),
         true <-
           {unit, net, fee} in [{"usd", "$" <> amount, "$" <> annual}, {"eur", amount <> " euros", annual <> " euros"}],
         true <- confirmed_currency?(account, document, text, unit, declared, total),
         true <- consistent_price?(document.attributes, total, String.upcase(unit)) do
      {:ok, with_price(document, total, String.upcase(unit))}
    else
      _ -> {:error, :missing_invoice_amount}
    end
  end

  defp confirmed_currency?(_, _, _, unit, unit, _), do: true
  defp confirmed_currency?(_, _, _, "eur", "euro", _), do: true

  # A conflicting billing currency needs an existing term for this exact year.
  defp confirmed_currency?(account, document, text, unit, declared, total) when declared in ~w(usd eur euro gbp) do
    with [[_, month, day, year]] <- Regex.scan(~r/\bstart date ([a-z]+) (\d{1,2}), (\d{4})\b/, text),
         {:ok, number} <- Map.fetch(@months, month),
         {:ok, start} <- Date.new(String.to_integer(year), String.to_integer(number), String.to_integer(day)),
         {:ok, term} <- prior_term(account, document, start, unit, total) do
      anniversary = Date.shift(start, year: 1)
      term.end_date in [anniversary, Date.add(anniversary, -1)]
    else
      _ -> false
    end
  end

  defp confirmed_currency?(_, _, _, _, _, _), do: false

  defp with_price(document, total, currency) do
    attrs =
      Map.merge(document.attributes || %{}, %{
        "invoice_amount" => Decimal.to_string(total),
        "invoice_currency" => currency
      })

    %{document | attributes: attrs}
  end

  # A prior term corroborates the commercial facts, never the signatures.
  # Only use this path for a single, explicitly named party to the order.
  @party ~r/this order form is entered into between (.{2,160}?) and tuist gmbh as of/u
  defp corroborated_order(document, account, text, domains) do
    with [order] <- order_numbers(text),
         [party] <- identifiers(text, @party),
         true <- paid?(document),
         true <- known_party?(account, document, text, domains, order, party),
         {:ok, term} <- matching_term(account, document, text) do
      with_price(document, term.total, term.currency)
    else
      _ -> nil
    end
  end

  defp known_party?(account, document, text, [], order, party) do
    name = String.downcase(account.name)
    contract = String.downcase(account.contract_id || "")
    buyer = Regex.escape(party)

    is_nil(billing_email(document)) and String.starts_with?(party, name <> " ") and
      text =~ ~r/\bcustomer: #{buyer}(?:, [^:]{1,100})? order no\.:/u and
      String.starts_with?(order, name <> "-") and
      known_order?(account, contract, order, name)
  end

  # A billing contact at an affiliate is not the buyer. Require the exact
  # contracting entity, order number and a separate primary-domain address.
  defp known_party?(account, document, text, [affiliate], order, party) do
    domain = String.downcase(account.primary_domain)

    party == String.downcase(account.legal_name || "") and order == String.downcase(account.contract_id || "") and
      affiliate_header?(text, affiliate) and not billing_matches?(document, domain) and
      identifiers(text, ~r/\bbilling address: [^@\s]+@([a-z0-9.-]+)\b/) == [domain] and
      is_nil(attribute_billing_email(document.attributes)) and known_contact_domain?(account, affiliate)
  end

  defp known_party?(_, _, _, _, _, _), do: false

  defp known_contact_domain?(account, affiliate) do
    not matches_domain?(affiliate, "tuist.dev") and
      Enum.any?(Repo.preload(account, :contacts).contacts, fn contact ->
        String.ends_with?(String.downcase(contact.email || ""), "@" <> affiliate)
      end)
  end

  defp affiliate_header?(text, affiliate) do
    with [name] <- identifiers(text, ~r/\bcustomer: ([^:]{2,160}?) order no\.:/u),
         [label | _] <- String.split(affiliate, ".") do
      name |> String.split() |> Enum.scan(&(&2 <> &1)) |> Enum.member?(label)
    else
      _ -> false
    end
  end

  defp known_order?(account, "", order, name) do
    blank?(account.legal_name) and order =~ ~r/^[a-z0-9]+-\d{4}$/ and
      Enum.any?(Repo.preload(account, :account_handles).account_handles, &(&1.handle == name))
  end

  defp known_order?(_, contract, order, _), do: order =~ ~r/^#{Regex.escape(contract)}(?:-\d+)?$/

  @term_start ~r/\bstart date (\d\d)-(\d\d|[a-z]{3})-(\d{4})\b/
  @net ~r/\bnet total \(excl\. vat\) (?:(usd|eur|gbp) )?((?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d\d)?)(?= |$)/
  defp matching_term(account, document, text) do
    with [[_, day, month, year]] <- Regex.scan(@term_start, text),
         %Date{} = start <- parse_date("#{year}-#{String.pad_leading(Map.get(@months, month, month), 2, "0")}-#{day}"),
         [months] <- identifiers(text, ~r/\binitial term (\d{1,3}) months\b/),
         [currency] <- identifiers(text, ~r/\bcurrency: (usd|eur|gbp)\b/),
         [[_, unit, amount]] <- Regex.scan(@net, text),
         true <- unit in ["", currency],
         total = to_decimal(amount),
         finish = start |> Date.shift(month: String.to_integer(months)) |> Date.add(-1),
         {:ok, term} <- prior_term(account, document, start, currency, total),
         true <- term.end_date == finish,
         true <- consistent_price?(document.attributes, total, term.currency) do
      {:ok, term}
    else
      _ -> nil
    end
  end

  @order_start ~r/\bstart date:? (?:(\d{1,2})[-. ]([a-z]+|\d{1,2})[-. ](\d{4})|([a-z]+) (\d{1,2}), (\d{4}))\b/
  @doc "Returns the first and last day stated by an order, or nil when its pages are silent or ambiguous."
  def period(document) do
    text = document.pages |> pages_text() |> String.downcase() |> String.replace(~r/\s+/u, " ")

    with [parts] <- @order_start |> Regex.scan(text, capture: :all_but_first) |> Enum.uniq(),
         [day, month, year] <- start_parts(parts),
         %Date{} = start <-
           parse_date("#{year}-#{pad(Map.get(@months, month, month))}-#{pad(day)}"),
         [months] <- identifiers(text, ~r/\bterm (\d{1,3}) months\b/) do
      {start, start |> Date.shift(month: String.to_integer(months)) |> Date.add(-1)}
    else
      _ -> nil
    end
  end

  defp start_parts(["", "", "", month, day, year]), do: [day, month, year]
  defp start_parts(parts), do: parts
  defp pad(value), do: String.pad_leading(value, 2, "0")

  defp prior_term(account, document, start, currency, total) do
    with %NaiveDateTime{} <- document.inserted_at,
         [%{total: %Decimal{}, inserted_at: %NaiveDateTime{}} = term] <-
           Enum.filter(Repo.preload(account, :terms).terms, &(&1.start_date == start)) do
      if term.source in ["atlas", "enterprise"] and term.currency == String.upcase(currency) and
           Decimal.equal?(term.total, total) and
           dates_match?(document.attributes, ~w(start_date period_start service_period_start), start) and
           dates_match?(document.attributes, @period_end_keys, term.end_date) and
           NaiveDateTime.before?(term.inserted_at, document.inserted_at),
         do: {:ok, term}
    else
      _ -> nil
    end
  end

  defp consistent_price?(attrs, total, currency) do
    Enum.all?(@amount_keys, fn key ->
      value = nested(attrs, key)
      blank?(value) or Decimal.equal?(to_decimal(value), total)
    end) and
      Enum.all?(@currency_keys, fn key ->
        value = nested(attrs, key)
        blank?(value) or (is_binary(value) and normalize_currency(value) == currency)
      end)
  end

  defp dates_match?(attrs, keys, date) do
    Enum.all?(keys, fn key ->
      value = nested(attrs, key)
      blank?(value) or parse_date(value) == date
    end)
  end

  @doc """
  Returns an account update map projected from the signed order form.

  Authoritative fields (`currency`, `current_value`, `next_renewal_date`,
  `segment`) are always included when extractable. Softer fields (`deal_stage`,
  `poc_end_date`) are included only when the account currently has no value
  for them, so manual stage curation is preserved.

  When `account` is nil the function returns the unfiltered projection (used
  by callers that want to inspect what would change).
  """
  def commercial_attrs(%Document{} = document, account \\ nil) do
    if paid?(document), do: project_attrs(document, account), else: %{}
  end

  defp project_attrs(document, account) do
    attrs = document.attributes || %{}

    base =
      %{}
      |> put_currency(attrs)
      |> put_current_value(attrs)
      |> put_next_renewal_date(attrs)
      |> put_lifecycle_to_customer()

    if account do
      base
      |> maybe_put_deal_stage(account)
      |> maybe_put_poc_end_date(account, attrs)
    else
      base
      |> put_deal_stage_unconditional()
      |> put_poc_end_date_unconditional(attrs)
    end
  end

  @doc """
  Extracts the billing email from an order form when available.

  The extractor prefers structured attributes and then scans labeled billing
  sections in the document pages. It deliberately avoids picking the first
  email in the whole document because sales contact emails can appear before
  the customer billing block.
  """
  def billing_email(%Document{} = document, pages \\ nil) do
    attribute_billing_email(document.attributes || %{}) ||
      text_billing_email(document, pages)
  end

  @doc """
  Extracts the billing address from an order form when available.

  The returned map uses Stripe's customer address field names.
  """
  def billing_address(%Document{} = document, pages \\ nil) do
    attribute_billing_address(document.attributes || %{}) ||
      text_billing_address(document, pages)
  end

  defp put_currency(map, attrs) do
    case Enum.find_value(@currency_keys, fn key -> normalize_currency(nested(attrs, key)) end) do
      nil -> map
      currency -> Map.put(map, :currency, currency)
    end
  end

  defp attribute_billing_email(attrs) when is_map(attrs) do
    Enum.find_value(@billing_email_paths, fn path ->
      attrs
      |> nested_path(path)
      |> valid_email()
    end)
  end

  defp attribute_billing_email(_attrs), do: nil

  defp attribute_billing_address(attrs) when is_map(attrs) do
    @billing_address_context_paths
    |> Enum.map(fn path -> address_from_context(nested_path(attrs, path)) end)
    |> merge_addresses()
    |> normalize_address()
  end

  defp attribute_billing_address(_attrs), do: nil

  defp text_billing_email(%Document{} = document, pages) do
    text = billing_pages_text(pages || document.pages)

    @billing_section_pattern
    |> Regex.scan(text, capture: :all_but_first)
    |> Enum.find_value(fn [section] -> first_email(section) end)
  end

  defp first_email(text) when is_binary(text) do
    case Regex.run(@email_pattern, text) do
      [email | _] -> valid_email(email)
      _match -> nil
    end
  end

  defp first_email(_text), do: nil

  defp valid_email(value) when is_binary(value) do
    value = value |> String.trim() |> String.downcase()

    case Regex.run(@email_pattern, value) do
      [email | _] -> email
      _match -> nil
    end
  end

  defp valid_email(_value), do: nil

  defp text_billing_address(%Document{} = document, pages) do
    text = billing_pages_text(pages || document.pages)

    @billing_section_pattern
    |> Regex.scan(text, capture: :all_but_first)
    |> Enum.map(fn [section] -> address_from_text(section) end)
    |> merge_addresses()
    |> normalize_address()
  end

  defp address_from_context(nil), do: nil

  defp address_from_context(context) when is_map(context) do
    context
    |> nested("address")
    |> case do
      %{} = address -> [address, context]
      _value -> [context]
    end
    |> Enum.map(&address_from_map/1)
    |> merge_addresses()
  end

  defp address_from_context(_context), do: nil

  defp address_from_map(map) when is_map(map) do
    %{
      line1: first_text_value(map, ~w(line1 street address billing_address address_line1)),
      line2: first_text_value(map, ~w(line2 address_line2)),
      city: first_text_value(map, ~w(city)),
      state: first_text_value(map, ~w(state province region)),
      postal_code: first_text_value(map, ~w(postal_code postal zip zip_code zip_postal_code)),
      country: first_text_value(map, ~w(country))
    }
  end

  defp address_from_map(_map), do: nil

  defp address_from_text(text) when is_binary(text) do
    @address_label_patterns
    |> Map.new(fn {field, pattern} -> {field, text_value(captured_value(pattern, text))} end)
  end

  defp address_from_text(_text), do: nil

  defp first_text_value(map, keys) do
    Enum.find_value(keys, fn key ->
      map
      |> nested(key)
      |> text_value()
    end)
  end

  defp captured_value(pattern, text) do
    case Regex.named_captures(pattern, text) do
      %{"value" => value} -> value
      _match -> nil
    end
  end

  defp text_value(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      value -> value
    end
  end

  defp text_value(_value), do: nil

  defp merge_addresses(addresses) do
    addresses
    |> List.wrap()
    |> Enum.reject(&is_nil/1)
    |> Enum.reduce(%{}, fn address, acc ->
      Enum.reduce([:line1, :line2, :city, :state, :postal_code, :country], acc, fn field, acc ->
        value = Map.get(address, field)

        if blank?(Map.get(acc, field)) and present?(value) do
          Map.put(acc, field, value)
        else
          acc
        end
      end)
    end)
  end

  defp normalize_address(address) when is_map(address) do
    address
    |> Enum.reduce(%{}, fn
      {:country, value}, acc ->
        case normalize_country(value) do
          nil -> acc
          country -> Map.put(acc, :country, country)
        end

      {field, value}, acc ->
        case text_value(value) do
          nil -> acc
          value -> Map.put(acc, field, value)
        end
    end)
    |> case do
      address when map_size(address) == 0 -> nil
      address -> address
    end
  end

  defp normalize_address(_address), do: nil

  defp normalize_country(value) when is_binary(value) do
    value = String.trim(value)

    if Regex.match?(~r/^[A-Za-z]{2}$/, value) do
      String.upcase(value)
    else
      Map.get(@country_codes, String.downcase(value))
    end
  end

  defp normalize_country(_value), do: nil

  defp put_current_value(map, attrs) do
    case Enum.find_value(@amount_keys, fn key -> nested(attrs, key) end) do
      nil -> map
      value -> Map.put(map, :current_value, to_decimal(value))
    end
    |> reject_nil(:current_value)
  end

  defp put_next_renewal_date(map, attrs) do
    case Enum.find_value(@period_end_keys, fn key -> parse_date(nested(attrs, key)) end) do
      nil -> map
      date -> Map.put(map, :next_renewal_date, date)
    end
  end

  defp put_lifecycle_to_customer(map), do: Map.put(map, :segment, :customer)

  defp put_deal_stage_unconditional(map), do: Map.put(map, :deal_stage, "closed_won")

  defp maybe_put_deal_stage(map, %Account{deal_stage: stage}) when is_binary(stage) and stage != "" do
    map
  end

  defp maybe_put_deal_stage(map, _account), do: Map.put(map, :deal_stage, "closed_won")

  defp put_poc_end_date_unconditional(map, attrs) do
    case Enum.find_value(@period_end_keys, fn key -> parse_date(nested(attrs, key)) end) do
      nil -> map
      date -> Map.put(map, :poc_end_date, date)
    end
  end

  defp maybe_put_poc_end_date(map, %Account{poc_end_date: %Date{}}, _attrs), do: map

  defp maybe_put_poc_end_date(map, _account, attrs), do: put_poc_end_date_unconditional(map, attrs)

  defp reject_nil(map, key) do
    case Map.get(map, key) do
      nil -> Map.delete(map, key)
      _value -> map
    end
  end

  defp to_decimal(%Decimal{} = value), do: value
  defp to_decimal(value) when is_integer(value), do: Decimal.new(value)
  defp to_decimal(value) when is_float(value), do: Decimal.from_float(value)

  defp to_decimal(value) when is_binary(value) do
    value
    |> String.replace(",", "")
    |> String.replace(~r/[^\d.\-]/, "")
    |> Decimal.parse()
    |> case do
      {decimal, ""} -> decimal
      _other -> nil
    end
  end

  defp to_decimal(_value), do: nil

  defp normalize_currency(value), do: Amounts.normalize_currency(value)

  defp parse_date(%Date{} = date), do: date

  defp parse_date(value) when is_binary(value) do
    case Date.from_iso8601(String.trim(value)) do
      {:ok, date} -> date
      {:error, _reason} -> nil
    end
  end

  defp parse_date(_value), do: nil

  defp context_text(%Document{} = document) do
    [
      document.title,
      document.original_filename,
      if(match?(%{name: _}, document.document_type), do: document.document_type.name),
      tags_text(document.tags)
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n")
    |> normalize_text()
  end

  defp tags_text(tags) when is_list(tags), do: Enum.map_join(tags, " ", & &1.name)
  defp tags_text(_tags), do: ""

  defp billing_pages_text(pages) when is_list(pages), do: pages_text(Enum.take(pages, 12))
  defp billing_pages_text(_pages), do: ""

  defp pages_text(pages) when is_list(pages) do
    pages
    |> Enum.map_join("\n", fn
      %DocumentPage{content: content} -> content
      %{content: content} -> content
      _other -> ""
    end)
  end

  defp pages_text(_pages), do: ""

  defp nested(map, key) when is_map(map) and is_binary(key) do
    atom_key =
      try do
        String.to_existing_atom(key)
      rescue
        ArgumentError -> nil
      end

    cond do
      Map.has_key?(map, key) -> Map.get(map, key)
      not is_nil(atom_key) and Map.has_key?(map, atom_key) -> Map.get(map, atom_key)
      true -> nil
    end
  end

  defp nested(_map, _key), do: nil

  defp nested_path(map, path) when is_map(map) and is_list(path) do
    Enum.reduce_while(path, map, fn key, acc ->
      case nested(acc, key) do
        nil -> {:halt, nil}
        value -> {:cont, value}
      end
    end)
  end

  defp nested_path(_map, _path), do: nil

  defp blank?(nil), do: true
  defp blank?(""), do: true
  defp blank?(value) when is_binary(value), do: String.trim(value) == ""
  defp blank?(_value), do: false

  defp present?(nil), do: false
  defp present?(""), do: false
  defp present?(_value), do: true

  defp normalize_text(value) when is_binary(value) do
    value
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9$€£.,]+/u, " ")
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end

  defp normalize_text(value), do: value |> inspect() |> normalize_text()
end
