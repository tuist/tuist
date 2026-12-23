defmodule Atlas.GTM.Broadcasts do
  @moduledoc """
  Builds immutable recipient snapshots and sends audience broadcasts.

  A broadcast waits as `awaiting_approval` until a second person approves it in the
  dashboard. Its delivery job is created only then.
  """

  import Ecto.Query

  alias Atlas.Audit
  alias Atlas.GTM.Audience
  alias Atlas.GTM.Audiences
  alias Atlas.GTM.Broadcast
  alias Atlas.GTM.Delivery
  alias Atlas.GTM.Subscriber
  alias Atlas.GTM.Workers.DeliverBroadcast
  alias Atlas.Repo
  alias Atlas.Users
  alias Atlas.Users.User
  alias Ecto.Multi

  @max_delivery_attempts 5

  def get_broadcast(id) when is_binary(id) do
    Broadcast
    |> Repo.get(id)
    |> case do
      nil -> nil
      broadcast -> Repo.preload(broadcast, [:audience, :sender, :decided_by, :deliveries])
    end
  end

  @doc """
  Broadcast history for an audience, newest first, paginated.
  """
  def list_broadcasts(%Audience{id: audience_id}, opts \\ []) do
    from(broadcast in Broadcast,
      where: broadcast.audience_id == ^audience_id,
      preload: [:sender, :decided_by]
    )
    |> Audiences.paginate_association([desc: dynamic([b], b.inserted_at)], opts)
  end

  def change_broadcast(%Audience{} = audience, attrs \\ %{}, sender \\ nil) do
    defaults = email_defaults()

    %Broadcast{audience_id: audience.id, sender_id: sender && sender.id}
    |> Broadcast.changeset(
      Map.merge(
        %{
          "from_name" => defaults[:from_name],
          "from_email" => defaults[:from_email],
          "reply_to_email" => defaults[:reply_to_email]
        },
        stringify_keys(attrs)
      )
    )
    |> validate_configured_address(:from_email)
    |> validate_configured_address(:reply_to_email)
  end

  # A broadcast speaks for the company, so an operator chooses its addresses, not the
  # sender: another sender could pose as someone, and another reply-to collect replies.
  defp validate_configured_address(changeset, field) do
    # Trimmed like the submitted address, so a stray newline in the setting refuses nobody.
    allowed =
      for {key, address} when key in [:from_email, :reply_to_email] and is_binary(address) <- email_defaults(),
          uniq: true,
          do: String.trim(address)

    Ecto.Changeset.validate_inclusion(changeset, field, allowed, message: "must be #{Enum.join(allowed, " or ")}")
  end

  @doc """
  Stores a broadcast and its recipients for a second person to decide on. Nothing is
  sent until `approve_broadcast/2`.
  """
  def queue_broadcast(%Audience{} = audience, attrs, sender \\ nil) when is_map(attrs) do
    recipients = Audiences.subscribed_recipients(audience)
    {expected_emails, attrs} = Map.pop(attrs, "expected_recipient_emails")
    changeset = audience |> change_broadcast(attrs, sender) |> Ecto.Changeset.put_change(:status, "awaiting_approval")

    cond do
      recipients == [] ->
        {:error, Ecto.Changeset.add_error(changeset, :audience_id, "has no subscribed recipients")}

      # A caller that had the recipients approved sends to those or to nobody.
      is_list(expected_emails) and Enum.map(recipients, & &1.email) != expected_emails ->
        {:error, :recipients_changed}

      true ->
        Multi.new()
        |> Multi.insert(:broadcast, changeset)
        |> Multi.run(:deliveries, fn repo, %{broadcast: broadcast} ->
          insert_deliveries(repo, broadcast, audience, recipients)
        end)
        |> Repo.transaction()
        |> case do
          {:ok, %{broadcast: broadcast}} ->
            broadcast = get_broadcast(broadcast.id)

            Audit.record(
              "gtm_broadcast.approval_requested",
              %{
                target_type: "gtm_broadcast",
                target_id: broadcast.id,
                target_label: broadcast.subject,
                metadata: %{audience_id: audience.id, recipients_count: broadcast.recipients_count}
              },
              actor: sender
            )

            {:ok, broadcast}

          {:error, :broadcast, failed_changeset, _changes} ->
            {:error, failed_changeset}

          {:error, _operation, reason, _changes} ->
            {:error, reason}
        end
    end
  end

  @doc """
  Broadcasts waiting for a second person, oldest first. With `:audience_id`, only that
  audience's, each with the recipients that person must judge.
  """
  def list_waiting_broadcasts(opts \\ []) do
    query =
      from(broadcast in Broadcast,
        where: broadcast.status == "awaiting_approval",
        order_by: [asc: broadcast.inserted_at],
        preload: [:audience, :sender]
      )

    case opts[:audience_id] do
      nil ->
        query

      audience_id ->
        query
        |> where(audience_id: ^audience_id)
        |> preload(deliveries: ^from(d in Delivery, order_by: d.recipient_email))
    end
    |> Repo.all()
  end

  @doc """
  Whether `user` may send a waiting broadcast: anyone with `gtm:write` except its sender.
  One whose sender is unknown cannot be sent, since nobody can be shown to be the second person.
  """
  def can_approve?(%Broadcast{sender_id: sender_id} = broadcast, %User{id: user_id} = user) when is_binary(sender_id),
    do: sender_id != user_id and can_reject?(broadcast, user)

  def can_approve?(_broadcast, _user), do: false

  @doc "Whether `user` may close a waiting broadcast. Its sender may, to withdraw a mistake."
  def can_reject?(%Broadcast{status: "awaiting_approval"}, %User{} = user), do: Users.has_scope?(user, "gtm:write")
  def can_reject?(_broadcast, _user), do: false

  @doc "Sends a waiting broadcast to the recipients it was stored with."
  def approve_broadcast(%Broadcast{} = broadcast, %User{} = user),
    do: decide(broadcast, user, "pending", &can_approve?/2)

  @doc "Closes a waiting broadcast without sending it."
  def reject_broadcast(%Broadcast{} = broadcast, %User{} = user),
    do: decide(broadcast, user, "rejected", &can_reject?/2)

  defp decide(%Broadcast{id: id}, user, status, allowed?) do
    Repo.transaction(fn ->
      # Locked, so two people deciding at once cannot both succeed.
      broadcast = Repo.one(from(b in Broadcast, where: b.id == ^id, lock: "FOR UPDATE"))
      if !allowed?.(broadcast, user), do: Repo.rollback(:not_allowed)

      broadcast =
        broadcast
        |> Ecto.Changeset.change(status: status, decided_by_id: user.id, decided_at: timestamp())
        |> Repo.update!()

      if status == "pending", do: %{"broadcast_id" => id} |> DeliverBroadcast.new() |> Oban.insert!()

      Audit.record(
        if(status == "pending", do: "gtm_broadcast.approved", else: "gtm_broadcast.rejected"),
        %{
          target_type: "gtm_broadcast",
          target_id: id,
          target_label: broadcast.subject,
          metadata: %{
            audience_id: broadcast.audience_id,
            sender_id: broadcast.sender_id,
            recipients_count: broadcast.recipients_count
          }
        },
        actor: user
      )

      get_broadcast(id)
    end)
  end

  @doc """
  How many times a single recipient is attempted before it is given up on.

  Bounds the resume worker so a permanently undeliverable address cannot be
  retried forever.
  """
  def max_delivery_attempts, do: @max_delivery_attempts

  def list_pending_deliveries(%Broadcast{id: broadcast_id}) do
    from(delivery in Delivery,
      where: delivery.broadcast_id == ^broadcast_id,
      where: delivery.status in ["pending", "failed"],
      where: delivery.attempts < @max_delivery_attempts,
      order_by: [asc: delivery.inserted_at],
      preload: [:subscriber, :audience]
    )
    |> Repo.all()
  end

  @doc """
  Broadcasts whose delivery run stopped part way through and still has work
  left, such as when the queue drained during a provider outage or the job was
  discarded after exhausting its attempts.

  Only broadcasts untouched since `stale_before` are returned so a run that is
  still in progress is left alone.
  """
  def list_resumable_broadcasts(%DateTime{} = stale_before) do
    resumable_deliveries =
      from(delivery in Delivery,
        where: delivery.broadcast_id == parent_as(:broadcast).id,
        where: delivery.status in ["pending", "failed"],
        where: delivery.attempts < @max_delivery_attempts,
        select: 1
      )

    from(broadcast in Broadcast,
      as: :broadcast,
      where: broadcast.status in ["pending", "sending", "failed"],
      where: broadcast.updated_at < ^stale_before,
      where: exists(resumable_deliveries),
      order_by: [asc: broadcast.inserted_at]
    )
    |> Repo.all()
  end

  @doc """
  Welcome and confirmation deliveries that never reached a terminal state, for
  the same reasons a broadcast stalls. These carry no broadcast, so they are
  resumed one job per delivery.
  """
  def list_resumable_automated_deliveries(%DateTime{} = stale_before) do
    from(delivery in Delivery,
      where: is_nil(delivery.broadcast_id),
      where: delivery.status in ["pending", "failed"],
      where: delivery.attempts < @max_delivery_attempts,
      where: delivery.updated_at < ^stale_before,
      order_by: [asc: delivery.inserted_at]
    )
    |> Repo.all()
  end

  def mark_sending(%Broadcast{} = broadcast) do
    broadcast
    |> Ecto.Changeset.change(status: "sending")
    |> Repo.update()
  end

  def finalize(%Broadcast{} = broadcast) do
    counts =
      from(delivery in Delivery,
        where: delivery.broadcast_id == ^broadcast.id,
        group_by: delivery.status,
        select: {delivery.status, count(delivery.id)}
      )
      |> Repo.all()
      |> Map.new()

    failed_count = Map.get(counts, "failed", 0)
    pending_count = Map.get(counts, "pending", 0)
    status = if failed_count == 0 and pending_count == 0, do: "sent", else: "failed"
    now = timestamp()

    result =
      broadcast
      |> Ecto.Changeset.change(%{
        status: status,
        delivered_count: Map.get(counts, "delivered", 0),
        failed_count: failed_count,
        skipped_count: Map.get(counts, "skipped", 0),
        sent_at: if(status == "sent", do: now)
      })
      |> Repo.update()

    tap(result, fn
      {:ok, updated} ->
        Audit.record("gtm_broadcast.#{updated.status}", %{
          interface: "worker",
          target_type: "gtm_broadcast",
          target_id: updated.id,
          target_label: updated.subject,
          metadata: %{
            audience_id: updated.audience_id,
            delivered_count: updated.delivered_count,
            failed_count: updated.failed_count,
            skipped_count: updated.skipped_count
          }
        })

      _result ->
        :ok
    end)
  end

  def update_delivery(%Delivery{} = delivery, attrs) do
    result =
      delivery
      |> Delivery.changeset(count_attempt(delivery, attrs))
      |> Repo.update()

    tap(result, fn
      {:ok, updated} when updated.status in ["delivered", "failed", "skipped"] ->
        Audit.record("gtm_delivery.#{updated.status}", %{
          interface: "worker",
          target_type: "gtm_delivery",
          target_id: updated.id,
          target_label: updated.recipient_email,
          metadata: %{
            audience_id: updated.audience_id,
            broadcast_id: updated.broadcast_id,
            kind: updated.kind,
            provider_message_id: updated.provider_message_id,
            error: updated.error
          }
        })

      _result ->
        :ok
    end)
  end

  # Every failed send counts, so a permanently undeliverable address stops being
  # resumed instead of being retried forever.
  defp count_attempt(%Delivery{} = delivery, %{status: "failed"} = attrs) do
    Map.put(attrs, :attempts, (delivery.attempts || 0) + 1)
  end

  defp count_attempt(_delivery, attrs), do: attrs

  defp insert_deliveries(repo, broadcast, audience, recipients) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    entries =
      Enum.map(recipients, fn subscriber ->
        %{
          id: Atlas.UUIDv7.generate(),
          broadcast_id: broadcast.id,
          audience_id: audience.id,
          subscriber_id: subscriber.id,
          kind: "broadcast",
          recipient_email: subscriber.email,
          recipient_name: Subscriber.display_name(subscriber),
          subject: broadcast.subject,
          status: "pending",
          inserted_at: now,
          updated_at: now
        }
      end)

    {_count, rows} = repo.insert_all(Delivery, entries, returning: true)

    broadcast
    |> Ecto.Changeset.change(recipients_count: length(entries))
    |> repo.update()
    |> case do
      {:ok, _broadcast} -> {:ok, rows}
      {:error, reason} -> {:error, reason}
    end
  end

  defp email_defaults do
    Application.get_env(:atlas, :gtm_email, [])
  end

  defp stringify_keys(attrs) do
    Map.new(attrs, fn
      {key, value} when is_atom(key) -> {Atom.to_string(key), value}
      pair -> pair
    end)
  end

  defp timestamp, do: DateTime.utc_now() |> DateTime.truncate(:second)
end
