defmodule Atlas.Inbox do
  @moduledoc """
  Handles inbound email webhooks from the Cloudflare inbox Worker.
  """

  import Ecto.Query

  alias Atlas.Accounts.Account
  alias Atlas.Accounts.Agents.EmailEventAgent
  alias Atlas.Accounts.Event
  alias Atlas.Accounts.EventRouting
  alias Atlas.Audit
  alias Atlas.Documents
  alias Atlas.Documents.Document
  alias Atlas.Inbox.Dkim
  alias Atlas.Inbox.EmailParser
  alias Atlas.Inbox.InboxEmail
  alias Atlas.Inbox.Workers.IngestEmail
  alias Atlas.Repo
  alias Atlas.Search
  alias Atlas.Support
  alias Atlas.Users.User

  require Logger

  def webhook_secret do
    config = Application.get_env(:atlas, :inbox, [])
    Keyword.get(config, :webhook_secret)
  end

  def allowed_sender_domains do
    config = Application.get_env(:atlas, :inbox, [])
    configured_domains = Keyword.get(config, :allowed_sender_domains)

    configured_domains
    |> List.wrap()
    |> Enum.map(&normalize_domain/1)
    |> Enum.reject(&is_nil/1)
    |> case do
      [] -> [Application.fetch_env!(:atlas, :allowed_email_domain)]
      domains -> domains
    end
  end

  @doc """
  Authorizes an inbound email by its sender.

  The Cloudflare worker only proves the message came through our relay (HMAC),
  not who sent it, so authenticity is decided here. The SMTP envelope sender
  is ignored: only the single address in the single
  `From` header field counts. It is authorized only when a DKIM signature that
  covers `From` cryptographically verifies with a signing domain aligned with
  the address's domain (see `domains_aligned?/2`), and then either:

    * the signing domain is in `allowed_sender_domains/0` (internal mail); or
    * the address matches an existing account by contact, handle, or primary
      domain. Account matching excludes internal domains, so this path can
      never authorize an allowlisted/internal domain on its own.

  Without the DKIM requirement anyone could write `From: cto@customer.example`
  and have the agent file forged timeline events, documents, and contacts on
  that customer's account.
  """
  def authorized_sender?(email), do: sender_check(email) == :ok

  @doc """
  Like `authorized_sender?/1`, but says why a sender is refused:
  `"no_single_from"`, `"no_aligned_signature"` or `"unknown_sender"` (signed,
  but neither internal nor matching an account). Staff see the reason on the
  Unverified inbox mail page.
  """
  def sender_check(email) do
    with {:from, address} when is_binary(address) <- {:from, sender_address(email)},
         domain when is_binary(domain) and domain != "" <- EmailParser.email_domain(address),
         {:aligned, [_ | _] = aligned} <-
           {:aligned, email |> Map.get(:raw) |> Dkim.verified_domains() |> Enum.filter(&domains_aligned?(domain, &1))} do
      allowed = allowed_sender_domains()

      if Enum.any?(aligned, &(&1 in allowed)) or match?(%{}, EventRouting.find_account([address])) do
        :ok
      else
        {:error, "unknown_sender"}
      end
    else
      {:aligned, _} -> {:error, "no_aligned_signature"}
      _ -> {:error, "no_single_from"}
    end
  end

  @doc """
  The participant addresses an authorized email vouches for: its sender plus
  the To, Cc and Reply-To addresses that a DKIM signature aligned with the
  sender covers.

  Unsigned headers can be added to a replayed, genuinely signed message, so
  the email agent only considers these addresses. `routing_addresses/2` and
  `contact_allowed?/3` then decide what each may do.
  """
  def trusted_addresses(email) do
    case sender_address(email) do
      nil -> []
      sender -> Enum.uniq([sender | signed_addresses(email, sender)])
    end
  end

  defp signed_addresses(email, sender) do
    domain = EmailParser.email_domain(sender)

    signed =
      email
      |> Map.get(:raw)
      |> Dkim.verified_signatures()
      |> Enum.filter(&domains_aligned?(domain, &1.domain))
      |> Enum.flat_map(& &1.signed_headers)

    # Only addresses written in the header itself count. The parser fills an
    # empty To from the SMTP envelope, which no signature covers, and reads
    # addresses out of some quoted display names.
    [to: "to", cc: "cc", reply_to: "reply-to"]
    |> Enum.filter(fn {_field, header} -> header in signed end)
    |> Enum.flat_map(fn {field, header} ->
      written = written_addresses(email.raw, header)
      email |> Map.get(field) |> List.wrap() |> Enum.map(&normalize_address(&1.email)) |> Enum.filter(&(&1 in written))
    end)
    |> Enum.reject(&is_nil/1)
  end

  @doc """
  The addresses that decide which account an email is filed on.

  A sender who matches an account files on that account. Otherwise a customer
  could name another customer's contact in `Cc` and write to that account's
  timeline. The given `addresses` decide only when the sender matches no
  account, as with mail from staff, or is already a contact of the account
  they match, as with a consultant who works for two customers.
  """
  def routing_addresses(_email, []), do: []

  def routing_addresses(email, addresses) do
    sender = sender_address(email)
    others = Enum.reject(addresses, &(normalize_address(&1) == sender))

    cond do
      is_nil(sender) or is_nil(EventRouting.find_account([sender])) -> addresses
      shares_account?(sender, EventRouting.find_account(others)) -> others
      true -> [sender]
    end
  end

  defp shares_account?(_sender, nil), do: false
  defp shares_account?(sender, %{account: account}), do: contact_of?(account.id, sender)

  @doc """
  Whether the email agent may save `address`, one of the email's trusted
  addresses, as a contact of the account the email is filed on.

  A contact authorizes that person's later mail, so a signature over the
  address is not enough: anyone who received a signed message can replay it to
  the inbox, and its signed `To` is then the attacker. A customer copying a
  consultant on mail to us looks the same as a customer's reply to an attacker
  who copied us, so the address must belong to this account already, as a
  contact or by its domain. Staff add anyone else by hand.

  Mail a person accepted on the review page may also add participants who belong
  to nobody, because the page listed them. It never adds another account's
  people: that would pull their later mail onto this account.
  """
  def contact_allowed?(email, account_id, address) do
    address = normalize_address(address)

    cond do
      contact_of?(account_id, address) ->
        true

      EventRouting.find_non_account([address]) ->
        false

      match = EventRouting.find_account([address]) ->
        match.account.id == account_id or at_domain_of?(account_id, address)

      true ->
        Map.get(email, :sender_accepted, false)
    end
  end

  # Two accounts can share a primary domain, and a lookup returns only one.
  defp at_domain_of?(account_id, address) do
    normalize_domain(Repo.get!(Account, account_id).primary_domain) == EmailParser.email_domain(address)
  end

  defp contact_of?(account_id, address) do
    account_id |> list_account_contacts() |> Enum.any?(&(&1.email == address))
  end

  def verify_timestamp(nil), do: {:error, :stale_timestamp}

  def verify_timestamp(timestamp) do
    case Integer.parse(timestamp) do
      {ts, ""} ->
        now = System.system_time(:second)

        if abs(now - ts) < 300 do
          :ok
        else
          {:error, :stale_timestamp}
        end

      _ ->
        {:error, :stale_timestamp}
    end
  end

  def verify_signature(raw_body, timestamp, signature, webhook_secret)
      when is_binary(raw_body) and is_binary(timestamp) and is_binary(webhook_secret) do
    expected =
      "sha256=" <>
        (:crypto.mac(:hmac, :sha256, webhook_secret, [timestamp, ".", raw_body])
         |> Base.encode16(case: :lower))

    if is_binary(signature) and byte_size(signature) == byte_size(expected) and
         Plug.Crypto.secure_compare(expected, signature) do
      :ok
    else
      {:error, :invalid_signature}
    end
  end

  def verify_signature(_raw_body, _timestamp, _signature, _webhook_secret), do: {:error, :invalid_signature}

  @doc """
  Persists a raw inbound email and enqueues an Oban job to process it.

  Called from the request path so the controller can verify HMAC/timestamp
  freshness inside the 5-minute window and then return 200 immediately. The
  Oban worker runs the LLM-backed pipeline with retries, so transient upstream
  failures (OpenAI 5xx, network blips) do not drop messages.
  """
  def persist_inbound(raw_email, opts \\ []) when is_binary(raw_email) do
    envelope = Keyword.get(opts, :envelope, %{})
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    attrs = %{
      raw_email: raw_email,
      envelope_from: Map.get(envelope, "from"),
      envelope_to: Map.get(envelope, "to"),
      received_at: now
    }

    with {:ok, inbox_email} <- attrs |> InboxEmail.create_changeset() |> Repo.insert(),
         {:ok, _job} <- IngestEmail.enqueue(inbox_email.id) do
      Audit.record(
        "inbox_email.received",
        %{
          target_type: "inbox_email",
          target_id: inbox_email.id,
          target_label: "Inbound email",
          metadata: %{
            "received_at" => inbox_email.received_at,
            "raw_email_bytes" => byte_size(raw_email),
            "has_envelope_sender" => present?(inbox_email.envelope_from),
            "has_envelope_recipient" => present?(inbox_email.envelope_to)
          }
        },
        interface: "api"
      )

      {:ok, inbox_email}
    end
  end

  @doc """
  Re-enqueues `IngestEmail` for every inbox_email currently in `failed`.
  Intended as a one-shot backfill after a processing bug is fixed; only
  `failed` rows are touched because they cannot have an in-flight Oban job.
  """
  def reenqueue_failed do
    ids =
      InboxEmail
      |> where([e], e.status == "failed")
      |> select([e], e.id)
      |> Repo.all()

    Enum.each(ids, &IngestEmail.enqueue/1)

    %{enqueued: length(ids)}
  end

  @doc """
  Processes a persisted inbound email: parses, authorizes the sender, runs the
  LLM agent, and stores derived events and PDF attachments. Records the outcome
  on the `inbox_emails` row.

  Returns `{:ok, outcome}` for terminal outcomes (captured, ignored, documents
  captured) and `{:error, reason}` for transient failures that should be retried.
  """
  def process_inbound(inbox_email_id) when is_binary(inbox_email_id) do
    case Repo.get(InboxEmail, inbox_email_id) do
      nil ->
        {:cancel, :not_found}

      %InboxEmail{status: status} = inbox_email when status in ["processed", "ignored"] ->
        {:ok, inbox_email.outcome || %{}}

      %InboxEmail{} = inbox_email ->
        do_process_inbound(inbox_email)
    end
  end

  @doc """
  Lists inbox emails ignored because their sender could not be verified and
  that no one has accepted yet, newest first, with the sender, subject and
  recipients parsed from the stored message for staff review.
  """
  def list_unverified_emails(params \\ %{}) do
    page =
      case Integer.parse(to_string(Map.get(params, "page", "1"))) do
        {page, ""} when page > 0 -> page
        _ -> 1
      end

    {rows, meta} =
      unverified_query()
      |> order_by([e], desc: e.received_at, desc: e.id)
      |> Flop.run(%Flop{page: page, page_size: 25})

    {Enum.map(rows, &unverified_summary/1), meta}
  end

  @doc """
  Shows what processing would do to each email that never finished, without
  running the email agent or writing anything.

  `status` is `"pending"` or `"failed"`. Either may still have a live job: mail
  that just arrived is pending, and a failed attempt is retried for a while.
  For mail that reaches the agent, the preview assumes the agent passes every
  trusted address to `find_account`, as its prompt says, and files the email.
  Oldest first, ten per page.
  """
  def preview_unfinished_emails(status, page) when status in ["pending", "failed"] do
    {rows, meta} =
      InboxEmail
      |> where([e], e.status == ^status)
      |> order_by([e], asc: e.received_at, asc: e.id)
      |> Flop.run(%Flop{page: page, page_size: 10})

    {Enum.map(rows, &preview/1), meta}
  end

  defp preview(%InboxEmail{} = inbox_email) do
    base = %{
      id: inbox_email.id,
      received_at: inbox_email.received_at,
      last_error: inbox_email.last_error && String.slice(inbox_email.last_error, 0, 500),
      from: [],
      subject: nil,
      pdf_attachments: 0,
      result: "crash",
      reason: nil,
      already_captured: false,
      account: nil,
      new_contacts: [],
      existing_contacts: []
    }

    # The emails may be stuck because reading or routing them raises.
    with {:ok, email} <- preview_step(base, fn -> EmailParser.parse(inbox_email.raw_email, envelope(inbox_email)) end),
         base = Map.merge(base, preview_headers(email)),
         {:ok, result} <- preview_step(base, fn -> preview_result(inbox_email, email) end) do
      Map.merge(base, result)
    end
  end

  defp preview_step(base, fun) do
    {:ok, fun.()}
  rescue
    error in DBConnection.ConnectionError -> reraise error, __STACKTRACE__
    error -> %{base | reason: inspect(error.__struct__)}
  end

  defp preview_headers(email) do
    %{
      from: email.from |> List.wrap() |> Enum.map(& &1.email),
      subject: email.subject,
      pdf_attachments: email |> EmailParser.pdf_attachments() |> length()
    }
  end

  defp preview_result(inbox_email, email) do
    if Support.support_address?(email) do
      Map.put(Support.preview_inbound(email, inbox_email.id), :result, "support_conversation")
    else
      check = inbox_check(inbox_email, email)

      cond do
        match?({:error, _reason}, check) -> %{result: "unverified", reason: elem(check, 1)}
        internal_only?(email) -> %{result: "internal"}
        true -> preview_agent(email, check)
      end
    end
  end

  defp preview_agent(email, check) do
    accepted? = check == :accepted
    trusted = if accepted?, do: participant_addresses(email), else: trusted_addresses(email)
    routing = routing_addresses(email, trusted)

    cond do
      EventRouting.find_non_account(trusted ++ routing) ->
        %{result: "not_filed", reason: "not_account"}

      match = EventRouting.find_account(routing) ->
        email
        |> Map.put(:sender_accepted, accepted?)
        |> preview_contacts(match.account, trusted)
        |> Map.merge(preview_event(email, match.account))

      true ->
        %{result: "not_filed", reason: "no_matching_account"}
    end
  end

  defp preview_contacts(email, account, trusted) do
    {existing, new} =
      trusted
      |> Enum.reject(&EventRouting.internal_email?/1)
      |> Enum.filter(&contact_allowed?(email, account.id, &1))
      |> Enum.split_with(&contact_of?(account.id, &1))

    %{account: account, new_contacts: new, existing_contacts: existing}
  end

  # A Message-ID can be on one timeline only. When another account has it, the
  # agent may still save the contacts, but storing the event fails. As in
  # `fetch_captured_event/3`, the same sender's event counts as this email's.
  defp preview_event(email, account) do
    event = Event |> Repo.get_by(source: "email", external_id: external_id(email)) |> Repo.preload(:account)

    cond do
      is_nil(event) ->
        %{result: "timeline"}

      event.account_id == account.id or
          (event.metadata || %{})["from"] == EmailParser.participant_metadata(email.from) ->
        %{result: "timeline", already_captured: true, account: event.account}

      true ->
        %{result: "not_filed", reason: "message_id_taken"}
    end
  end

  defp unverified_query do
    where(
      InboxEmail,
      [e],
      e.status == "ignored" and is_nil(e.sender_accepted_at) and
        fragment("?->>'reason' = 'unauthorized_sender'", e.outcome)
    )
  end

  # `participants` lists every address accepting would trust (From, To, Cc,
  # Reply-To, parsed with the same envelope as processing), so staff see
  # exactly what may become a contact.
  defp unverified_summary(%InboxEmail{} = inbox_email) do
    email = EmailParser.parse(inbox_email.raw_email, envelope(inbox_email))
    sender = email.from |> List.wrap() |> Enum.map_join(", ", & &1.email)
    participants = participant_addresses(email)

    %{
      id: inbox_email.id,
      received_at: inbox_email.received_at,
      sender: if(sender == "", do: inbox_email.envelope_from, else: sender),
      subject: email.subject,
      participants: participants,
      reason: (inbox_email.outcome || %{})["sender_check"],
      account: accepted_account(email, participants)
    }
  end

  # The account the agent's find_account returns once this mail is accepted, or
  # nil when accepting files nothing.
  defp accepted_account(email, participants) do
    routing = routing_addresses(email, participants)

    with nil <- EventRouting.find_non_account(participants ++ routing),
         %{account: account} <- EventRouting.find_account(routing) do
      account
    else
      _ -> nil
    end
  end

  defp participant_addresses(email) do
    email
    |> EmailParser.participant_emails()
    |> Enum.map(&normalize_address/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end

  @doc """
  Accepts an inbox email whose sender could not be verified, on `user`'s say,
  and queues it for processing as if its sender had been verified: the email
  agent may then file it on an account and add its participants as contacts.

  Only staff with `accounts:write` may accept. This is deliberately not an MCP
  or agent tool: an unverified message must not reach the agent without a
  person deciding so.
  """
  def accept_unverified_email(id, %User{} = user) do
    if Atlas.Users.has_scope?(user, "accounts:write") do
      Repo.transaction(fn ->
        with {:ok, id} <- Atlas.UUIDv7.cast(id),
             %InboxEmail{} = inbox_email <-
               unverified_query() |> where([e], e.id == ^id) |> lock("FOR UPDATE") |> Repo.one(),
             {:ok, accepted} <- inbox_email |> InboxEmail.accept_sender_changeset(user.id) |> Repo.update(),
             {:ok, _job} <- IngestEmail.enqueue(accepted.id) do
          Audit.record(
            "inbox_email.sender_accepted",
            %{
              target_type: "inbox_email",
              target_id: accepted.id,
              target_label: "Inbound email",
              metadata: %{"sender_check" => (inbox_email.outcome || %{})["sender_check"]}
            },
            interface: "dashboard",
            actor_id: user.id,
            actor_email: user.email
          )

          accepted
        else
          {:error, reason} -> Repo.rollback(reason)
          _ -> Repo.rollback(:not_found)
        end
      end)
    else
      {:error, :unauthorized}
    end
  end

  defp envelope(%InboxEmail{} = inbox_email) do
    %{"from" => inbox_email.envelope_from, "to" => inbox_email.envelope_to}
    |> Enum.reject(fn {_k, v} -> is_nil(v) or v == "" end)
    |> Map.new()
  end

  defp do_process_inbound(%InboxEmail{} = inbox_email) do
    email = EmailParser.parse(inbox_email.raw_email, envelope(inbox_email))

    {result, check} =
      if Support.support_address?(email) do
        {Support.ingest_inbound(email, inbox_email.id), :ok}
      else
        check = inbox_check(inbox_email, email)
        {ingest_parsed_email(email, check), check}
      end

    record_outcome(inbox_email, result, check)
    result
  end

  # A staff member accepted this sender on the Unverified inbox mail page; that
  # decision stands in for the DKIM check.
  defp inbox_check(%InboxEmail{sender_accepted_at: nil}, email), do: sender_check(email)
  defp inbox_check(%InboxEmail{}, _email), do: :accepted

  def ingest_email(raw_email, opts \\ []) when is_binary(raw_email) do
    envelope = Keyword.get(opts, :envelope, %{})
    email = EmailParser.parse(raw_email, envelope)

    ingest_parsed_email(email, sender_check(email))
  end

  defp ingest_parsed_email(email, check) do
    cond do
      match?({:error, _reason}, check) ->
        Logger.info("Ignoring inbound inbox email: unauthorized sender")
        {:ignored, :unauthorized_sender}

      internal_only?(email) ->
        # No external counterparty for the agent to reason about — a common
        # shape is "forward personal PDF to inbox@atlas.tuist.dev for the
        # library." Skip the LLM entirely and let the unmatched-attachment
        # path store any PDFs deterministically.
        ingest_ignored_email(email, %{"status" => "ignored", "reason" => "internal_email"})

      true ->
        ingest_authorized_email(email, check)
    end
  end

  # True when every participant address is either on an allowed sender domain
  # (e.g. tuist.dev) or on atlas.tuist.dev itself. Empty participants counts
  # as internal so a malformed message can't sneak past the shortcut into
  # the LLM path.
  defp internal_only?(email) do
    email
    |> EmailParser.participant_emails()
    |> Enum.reject(&(is_nil(&1) or &1 == ""))
    |> case do
      [] -> true
      addresses -> Enum.all?(addresses, &EventRouting.internal_email?/1)
    end
  end

  defp record_outcome(%InboxEmail{} = inbox_email, result, check) do
    attrs =
      case {outcome_attrs(result), check} do
        {%{outcome: outcome} = attrs, {:error, reason}} -> %{attrs | outcome: Map.put(outcome, "sender_check", reason)}
        {attrs, _check} -> attrs
      end

    result =
      inbox_email
      |> InboxEmail.status_changeset(attrs)
      |> Repo.update()

    case result do
      {:ok, updated} = success ->
        audit_inbox_outcome(updated)
        success

      error ->
        error
    end
  end

  defp outcome_attrs({:ok, %{status: :documents_captured, reason: reason, documents: documents}}) do
    %{
      status: "processed",
      processed_at: now(),
      outcome: %{
        "status" => "documents_captured",
        "reason" => to_string(reason),
        "document_ids" => Enum.map(documents, & &1.id)
      },
      last_error: nil
    }
  end

  defp outcome_attrs({:ok, %{thread: thread, message: message}}) do
    %{
      status: "processed",
      processed_at: now(),
      outcome: %{
        "status" => "support_captured",
        "support_thread_id" => thread.id,
        "support_message_id" => message.id
      },
      last_error: nil
    }
  end

  defp outcome_attrs({:ok, %Event{} = event}) do
    %{
      status: "processed",
      processed_at: now(),
      outcome: %{"status" => "captured", "event_id" => event.id},
      last_error: nil
    }
  end

  defp outcome_attrs({:ignored, reason}) do
    %{
      status: "ignored",
      processed_at: now(),
      outcome: %{"status" => "ignored", "reason" => to_string(reason)},
      last_error: nil
    }
  end

  defp outcome_attrs({:error, reason}) do
    %{status: "failed", last_error: inspect(reason)}
  end

  defp outcome_attrs(_other), do: %{status: "failed", last_error: "unknown result"}

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)

  # Mail a person accepted trusts every participant the review page listed.
  defp ingest_authorized_email(email, check) do
    accepted? = check == :accepted

    trusted = if accepted?, do: participant_addresses(email), else: trusted_addresses(email)

    account = email |> routing_addresses(trusted) |> EventRouting.find_account()

    verified = %{
      trusted_addresses: trusted,
      sender_accepted: accepted?
    }

    case EmailEventAgent.run(Map.merge(email, verified)) do
      {:ok, %{status: "captured"} = result} ->
        with {:ok, event} <- fetch_captured_event(email, account, result),
             {:ok, documents} <- store_pdf_attachments(email, event) do
          attach_document_ids(event, documents)
        else
          # A retry cannot free the Message-ID, so keep the attachments
          # unmatched instead of running the agent again.
          {:error, :message_id_taken} -> ingest_ignored_email(email, %{"reason" => "no_matching_account"})
          error -> error
        end

      {:ok, %{status: "ignored"} = result} ->
        ingest_ignored_email(email, result)

      # The classifier agent occasionally runs out of turns without submitting
      # a result. Dropping the message with the PDF still attached is worse
      # than storing it as unmatched: the timeline entry is recoverable, but
      # a lost PDF is not. Fall back to the unmatched-attachment path.
      {:error, :no_result_submitted} ->
        Logger.warning("EmailEventAgent submitted no result; storing attachments as unmatched")
        ingest_ignored_email(email, %{"status" => "ignored", "reason" => "agent_no_result"})

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp ingest_ignored_email(email, result) do
    reason = ignored_reason(result)

    with {:ok, documents} <- store_pdf_attachments(email, {:unmatched, reason}) do
      case documents do
        [] ->
          Logger.info("Ignoring inbound inbox email: #{reason}")
          {:ignored, reason}

        documents ->
          Logger.info("Captured inbound inbox email attachments without account: #{reason}")
          {:ok, %{status: :documents_captured, reason: reason, documents: documents}}
      end
    end
  end

  defp ignored_reason(result) do
    case result_value(result, :reason) do
      "internal_email" -> :internal_email
      :internal_email -> :internal_email
      "not_account" -> :not_account
      :not_account -> :not_account
      "agent_no_result" -> :agent_no_result
      :agent_no_result -> :agent_no_result
      _ -> :no_matching_account
    end
  end

  defp fetch_captured_event(email, account, result) do
    maybe_log_invalid_captured_ids(result)

    # Senders choose their Message-ID, so another account's event can carry the
    # same one. Attachments may only join an event of the account this email
    # routes to, or one stored for this sender. A copy delivered through a
    # mailing list has the same Message-ID but a rewritten From.
    from = EmailParser.participant_metadata(email.from)

    events =
      Event
      |> where([event], event.source == "email" and event.external_id == ^external_id(email))
      |> order_by([event], desc: event.inserted_at)
      |> Repo.all()

    ours =
      Enum.find(events, &((account && &1.account_id == account.account.id) || (&1.metadata || %{})["from"] == from))

    cond do
      ours -> {:ok, ours}
      events == [] -> {:error, {:invalid_agent_result, result}}
      true -> {:error, :message_id_taken}
    end
  end

  defp store_pdf_attachments(email, %Event{} = event) do
    store_pdf_attachments(email, event, &find_or_create_attachment_document/3)
  end

  defp store_pdf_attachments(email, {:unmatched, reason}) do
    store_pdf_attachments(email, {:unmatched, reason}, &find_or_create_attachment_document/3)
  end

  defp store_pdf_attachments(email, context, find_or_create) do
    email
    |> EmailParser.pdf_attachments()
    |> Enum.reduce_while({:ok, []}, fn attachment, {:ok, documents} ->
      case find_or_create.(email, context, attachment) do
        {:ok, %Document{} = document} -> {:cont, {:ok, [document | documents]}}
        {:error, reason} -> {:halt, {:error, {:attachment_document_failed, attachment.filename, reason}}}
      end
    end)
    |> case do
      {:ok, documents} -> {:ok, Enum.reverse(documents)}
      {:error, reason} -> {:error, reason}
    end
  end

  defp find_or_create_attachment_document(email, %Event{} = event, attachment) do
    case existing_attachment_document(event, attachment) do
      %Document{} = document ->
        {:ok, document}

      nil ->
        Documents.create_from_binary(attachment.body, attachment_document_attrs(email, event, attachment))
    end
  end

  defp find_or_create_attachment_document(email, {:unmatched, reason}, attachment) do
    case existing_attachment_document(email, attachment) do
      %Document{} = document ->
        {:ok, document}

      nil ->
        Documents.create_from_binary(attachment.body, attachment_document_attrs(email, reason, attachment))
    end
  end

  defp existing_attachment_document(%Event{} = event, attachment) do
    Document
    |> where([document], document.source == "email")
    |> where([document], document.account_id == ^event.account_id)
    |> where([document], fragment("?->'email'->>'event_id' = ?", document.attributes, ^event.id))
    |> where(
      [document],
      fragment("?->'email'->>'attachment_checksum_sha256' = ?", document.attributes, ^attachment.checksum_sha256)
    )
    |> Repo.one()
  end

  defp existing_attachment_document(email, attachment) do
    event_external_id = external_id(email)

    match =
      Document
      |> where([document], document.source == "email")
      |> where([document], is_nil(document.account_id))
      |> where([document], fragment("?->'email'->>'event_external_id' = ?", document.attributes, ^event_external_id))
      |> where(
        [document],
        fragment("?->'email'->>'attachment_checksum_sha256' = ?", document.attributes, ^attachment.checksum_sha256)
      )
      |> Repo.one()

    # Same email retrying — return the existing per-message row. Otherwise
    # a different email is forwarding the same PDF (e.g. a reply on the
    # same thread that also CCs inbox). Storage keys are checksum-derived,
    # so inserting again would trip the unique constraint; reuse whatever
    # row already holds those bytes.
    match || existing_attachment_document_by_checksum(attachment)
  end

  defp existing_attachment_document_by_checksum(attachment) do
    Document
    |> where([document], document.source == "email")
    |> where(
      [document],
      fragment("?->'email'->>'attachment_checksum_sha256' = ?", document.attributes, ^attachment.checksum_sha256)
    )
    |> limit(1)
    |> Repo.one()
  end

  defp attachment_document_attrs(email, %Event{} = event, attachment) do
    filename = pdf_document_filename(attachment.filename)

    %{
      "original_filename" => filename,
      "content_type" => "application/pdf",
      "source" => "email",
      "account_id" => event.account_id,
      "uploaded_by_id" => nil,
      "attributes" => %{
        "email" => %{
          "event_id" => event.id,
          "event_external_id" => event.external_id,
          "message_id" => email.message_id,
          "subject" => email.subject,
          "attachment_filename" => attachment.filename,
          "attachment_document_filename" => filename,
          "attachment_content_type" => attachment.content_type,
          "attachment_checksum_sha256" => attachment.checksum_sha256
        }
      }
    }
  end

  defp attachment_document_attrs(email, reason, attachment)
       when reason in [:internal_email, :no_matching_account, :not_account, :agent_no_result] do
    filename = pdf_document_filename(attachment.filename)

    %{
      "original_filename" => filename,
      "content_type" => "application/pdf",
      "source" => "email",
      "account_id" => nil,
      "uploaded_by_id" => nil,
      "attributes" => %{
        "email" => %{
          "event_external_id" => external_id(email),
          "message_id" => email.message_id,
          "subject" => email.subject,
          "date" => email.date_header,
          "from" => EmailParser.participant_metadata(email.from),
          "to" => EmailParser.participant_metadata(email.to),
          "cc" => EmailParser.participant_metadata(email.cc),
          "reply_to" => EmailParser.participant_metadata(email.reply_to),
          "participants" => EmailParser.participant_metadata(email.participants),
          "routing_reason" => Atom.to_string(reason),
          "attachment_filename" => attachment.filename,
          "attachment_document_filename" => filename,
          "attachment_content_type" => attachment.content_type,
          "attachment_checksum_sha256" => attachment.checksum_sha256
        }
      }
    }
  end

  defp attach_document_ids(event, []), do: {:ok, event}

  defp attach_document_ids(%Event{} = event, documents) do
    document_ids = documents |> Enum.map(& &1.id) |> Enum.uniq()

    metadata =
      event.metadata
      |> Kernel.||(%{})
      |> Map.update("attachment_document_ids", document_ids, fn existing ->
        existing |> List.wrap() |> Kernel.++(document_ids) |> Enum.uniq()
      end)

    event
    |> Event.changeset(%{metadata: metadata})
    |> Repo.update()
    |> tap(fn
      {:ok, updated_event} -> Search.index_account_event(updated_event)
      _result -> :ok
    end)
  end

  defp pdf_document_filename(filename) when is_binary(filename) do
    filename = Path.basename(filename)

    if filename |> String.downcase() |> String.ends_with?(".pdf") do
      filename
    else
      filename <> ".pdf"
    end
  end

  defp pdf_document_filename(_filename), do: "attachment.pdf"

  @doc """
  Finds an Atlas account matching any of the given email addresses.

  Filters out internal (Tuist) addresses, then tries contact email,
  account handle, and primary domain in that order.
  """
  def find_account(emails) when is_list(emails) do
    EventRouting.find_account(emails)
  end

  def find_non_account(emails) when is_list(emails) do
    EventRouting.find_non_account(emails)
  end

  @doc """
  Stores an email as an account timeline event using params supplied by the agent.

  `email` is the parsed email struct (provides metadata and deduplication key).
  `params` is the map from the `store_email_event` tool call:
  `account_id`, `title`, `summary`, `markdown`, `participants`, `occurred_at`, `matched_on`.
  """
  def store_email_event(email, params) do
    occurred_at = resolve_occurred_at(params, email)
    markdown = EmailParser.truncate(params["markdown"] || email.markdown, 16_000)
    summary = resolve_summary(params, email)

    attrs = %{
      "external_id" => external_id(email),
      "source" => "email",
      "kind" => "email",
      "title" => params["title"] || email.subject || "Email conversation",
      "body" => event_body(summary, markdown),
      "occurred_at" => occurred_at,
      "account_id" => params["account_id"],
      "metadata" => %{
        "message_id" => email.message_id,
        "subject" => email.subject,
        "date" => email.date_header,
        "from" => EmailParser.participant_metadata(email.from),
        "to" => EmailParser.participant_metadata(email.to),
        "cc" => EmailParser.participant_metadata(email.cc),
        "reply_to" => EmailParser.participant_metadata(email.reply_to),
        "participants" => EmailParser.participant_metadata(email.participants),
        "agent_participants" => params["participants"] || [],
        "summary" => summary,
        "markdown" => markdown,
        "matched_on" => params["matched_on"],
        "envelope" => email.envelope
      }
    }

    upsert_email_event(attrs)
  end

  @doc """
  Returns all contacts for an account, ordered by name.
  """
  def list_account_contacts(account_id) do
    EventRouting.list_account_contacts(account_id)
  end

  @doc """
  Creates or updates a contact for an account, identified by `(account_id, email)`.

  Skips internal addresses (atlas.tuist.dev and the configured allowed domain).
  `params` keys: `"email"`, `"full_name"`, `"title"` (optional), `"notes"` (optional).
  Returns `{:ok, contact}`, `{:ok, :skipped}`, or `{:error, changeset}`.
  """
  def upsert_contact(account_id, params) do
    EventRouting.upsert_contact(account_id, params)
  end

  defp resolve_occurred_at(params, email) do
    parse_occurred_at(params["occurred_at"]) ||
      email.occurred_at ||
      DateTime.utc_now() |> DateTime.truncate(:second)
  end

  defp resolve_summary(params, email) do
    case params["summary"] do
      s when is_binary(s) and s != "" -> s
      _ -> fallback_summary(email)
    end
  end

  defp fallback_summary(%{subject: subject, participants: participants}) do
    participant_count = length(participants)

    if is_binary(subject) and subject != "" do
      "Inbound email captured for this account. Subject: #{subject}. Participants detected: #{participant_count}."
    else
      "Inbound email captured for this account. Participants detected: #{participant_count}."
    end
  end

  defp event_body(summary, nil), do: summary
  defp event_body(summary, ""), do: summary
  defp event_body(summary, markdown), do: summary <> "\n\n---\n\n" <> markdown

  defp upsert_email_event(attrs) do
    case Repo.get_by(Event, source: "email", external_id: attrs["external_id"], account_id: attrs["account_id"]) do
      nil ->
        %Event{}
        |> Event.changeset(attrs)
        |> Repo.insert()
        |> tap(fn
          {:ok, event} ->
            Search.index_account_event(event)

          _ ->
            :ok
        end)

      event ->
        {:ok, event}
    end
  end

  defp external_id(%{message_id: message_id}) when is_binary(message_id) and message_id != "" do
    "message-id:#{message_id}"
  end

  defp external_id(%{raw: raw_email}) do
    "sha256:" <> (:crypto.hash(:sha256, raw_email) |> Base.encode16(case: :lower))
  end

  defp parse_occurred_at(nil), do: nil

  defp parse_occurred_at(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, datetime, _offset} -> DateTime.truncate(datetime, :second)
      _ -> nil
    end
  end

  # The sender is the one address in the single From header field. The SMTP
  # envelope sender is never mixed in: it is chosen independently of the
  # signed header, so pairing it with someone else's valid signature would
  # authorize an address that signature never vouched for. Header-name
  # differences between the DKIM verifier and the MIME parser (`From :` versus
  # `From:`, a second From field) could make them read different senders, so
  # anything but exactly one plainly written From field is refused.
  defp sender_address(email) do
    with raw when is_binary(raw) <- Map.get(email, :raw),
         [written] when is_binary(written) <- plain_from_addresses(raw),
         # The parser fills `from` from the envelope when it reads no From
         # header (a leading blank line hides every header from it), so the
         # parsed headers must hold the From the raw check saw.
         true <- Map.has_key?(Map.get(email, :headers) || %{}, "from"),
         [%{email: address}] <- List.wrap(email.from),
         ^written <- normalize_address(address) do
      written
    else
      _ -> nil
    end
  end

  # The addresses of the single plainly written From field, or [] when there
  # is not exactly one. The MIME parser keeps only the first address of
  # `From: a, b`, so the raw field must hold exactly one address too.
  defp plain_from_addresses(raw) do
    fields = header_fields(raw)

    case Enum.filter(fields, fn {name, _value} -> String.downcase(name) == "from" end) do
      [_from] ->
        if Enum.all?(fields, fn {name, _value} -> name == String.trim(name) end),
          do: written_addresses(raw, "from"),
          else: []

      _ ->
        []
    end
  end

  # The addresses in every `name` field, without its quoted strings and
  # comments. The MIME parser reads `"e\" <a@x>, \"" <b@x>` and
  # `(a@x) <b@x>` as `a@x`, although both come from `b@x`, so a parsed address
  # counts only when it is also here. A malformed entry is nil.
  defp written_addresses(raw, name) do
    for {field, value} <- header_fields(raw),
        String.downcase(field) == name,
        entry <- value |> strip_quotes_and_comments() |> String.split(~r/[,;:]/),
        String.contains?(entry, "@") do
      case Regex.run(~r/\A(?:[^<>]*<\s*([^\s<>@]+@[^\s<>@]+)\s*>|\s*([^\s<>@]+@[^\s<>@]+))\s*\z/, entry) do
        nil -> nil
        match -> match |> List.last() |> normalize_address()
      end
    end
  end

  # Real names hold stray quotes and parentheses, as in `Maya :) <a@x>`. Text
  # with one `@` has only one address to read, so it is kept as written. With
  # more, no address can be told apart from quoted text.
  defp strip_quotes_and_comments(value) do
    case unquoted(value, :text, []) do
      :unbalanced -> if length(String.split(value, "@")) == 2, do: value, else: ""
      stripped -> stripped
    end
  end

  # Quotes and comments can contain each other's delimiters, so whichever opens
  # first wins. One pass over the bytes keeps a hostile header cheap. The state
  # is `:text`, `:quote` or the depth of nested comments.
  defp unquoted("", :text, acc), do: acc |> Enum.reverse() |> IO.iodata_to_binary()
  defp unquoted("", _open, _acc), do: :unbalanced
  defp unquoted(<<?\\, _escaped, rest::binary>>, state, acc) when state != :text, do: unquoted(rest, state, acc)
  defp unquoted(<<?", rest::binary>>, :text, acc), do: unquoted(rest, :quote, [?\s | acc])
  defp unquoted(<<?", rest::binary>>, :quote, acc), do: unquoted(rest, :text, acc)
  defp unquoted(<<?(, rest::binary>>, :text, acc), do: unquoted(rest, 1, [?\s | acc])
  defp unquoted(<<?(, rest::binary>>, depth, acc) when is_integer(depth), do: unquoted(rest, depth + 1, acc)
  defp unquoted(<<?), _rest::binary>>, :text, _acc), do: :unbalanced
  defp unquoted(<<?), rest::binary>>, 1, acc), do: unquoted(rest, :text, acc)
  defp unquoted(<<?), rest::binary>>, depth, acc) when is_integer(depth), do: unquoted(rest, depth - 1, acc)
  defp unquoted(<<byte, rest::binary>>, :text, acc), do: unquoted(rest, :text, [byte | acc])
  defp unquoted(<<_byte, rest::binary>>, state, acc), do: unquoted(rest, state, acc)

  defp header_fields(raw) do
    raw
    |> String.split(~r/\r?\n\r?\n/, parts: 2)
    |> hd()
    |> String.split(~r/\r?\n(?![ \t])/)
    |> Enum.reject(&(&1 == ""))
    |> Enum.map(fn field ->
      case String.split(field, ":", parts: 2) do
        [name, value] -> {name, value}
        [name] -> {name, ""}
      end
    end)
  end

  defp normalize_address(address) when is_binary(address) do
    address
    |> String.trim()
    |> String.downcase()
    |> case do
      "" -> nil
      address -> address
    end
  end

  defp normalize_address(_address), do: nil

  @doc """
  Whether a DKIM `signing_domain` may authenticate a `domain` sender.

  Alignment is unidirectional: a key for the sender domain itself or one of its
  parents may sign for it (so `tuist.dev` signs `team.tuist.dev`), but a
  subdomain key must NOT authorize the parent. This is a security boundary: it
  prevents a compromised `evil.tuist.dev` key from forging `tuist.dev` mail.
  """
  def domains_aligned?(domain, signing_domain) do
    domain == signing_domain or String.ends_with?(domain, "." <> signing_domain)
  end

  defp normalize_domain(domain) when is_binary(domain) do
    domain
    |> String.trim()
    |> String.downcase()
    |> case do
      "" -> nil
      domain -> domain
    end
  end

  defp normalize_domain(_domain), do: nil

  defp present?(value) when is_binary(value), do: String.trim(value) != ""
  defp present?(_value), do: false

  defp audit_inbox_outcome(%InboxEmail{} = inbox_email) do
    action =
      case inbox_email.status do
        "processed" -> "inbox_email.processed"
        "ignored" -> "inbox_email.ignored"
        "failed" -> "inbox_email.failed"
      end

    Audit.record(
      action,
      %{
        target_type: "inbox_email",
        target_id: inbox_email.id,
        target_label: "Inbound email",
        metadata: %{
          "status" => inbox_email.status,
          "processed_at" => inbox_email.processed_at,
          "outcome" => inbox_email.outcome || %{}
        }
      },
      interface: "worker"
    )
  end

  defp maybe_log_invalid_captured_ids(result) do
    invalid_ids =
      [event_id: result_value(result, :event_id), account_id: result_value(result, :account_id)]
      |> Enum.reject(fn {_key, value} -> valid_uuid?(value) end)

    if invalid_ids != [] do
      details =
        invalid_ids
        |> Enum.map_join(", ", fn {key, value} -> "#{key}=#{inspect(value)}" end)

      Logger.warning("email_event_agent returned invalid captured identifiers: #{details}")
    end
  end

  defp result_value(result, key) when is_map(result) do
    Map.get(result, key) || Map.get(result, Atom.to_string(key))
  end

  defp valid_uuid?(nil), do: true
  defp valid_uuid?(value) when is_binary(value), do: match?({:ok, _}, Atlas.UUIDv7.cast(value))
  defp valid_uuid?(_value), do: false
end
