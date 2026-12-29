defmodule Atlas.GTM.BroadcastsTest do
  use Atlas.DataCase, async: true
  use Oban.Testing, repo: Atlas.Repo

  alias Atlas.Audit
  alias Atlas.Audit.Activity
  alias Atlas.GTM.Audience
  alias Atlas.GTM.Audiences
  alias Atlas.GTM.Broadcasts
  alias Atlas.GTM.Delivery
  alias Atlas.GTM.Subscriber
  alias Atlas.GTM.Workers.DeliverBroadcast
  alias Atlas.Users.User

  test "stores an immutable delivery snapshot without sending it" do
    {audience, subscriber} = audience_with_subscriber!()

    assert {:ok, broadcast} =
             Broadcasts.queue_broadcast(audience, %{
               subject: "August update",
               body_markdown: "Hello from **Atlas**."
             })

    assert broadcast.status == "awaiting_approval"
    assert broadcast.recipients_count == 1
    refute_enqueued(worker: DeliverBroadcast)
    assert Broadcasts.list_resumable_broadcasts(DateTime.add(DateTime.utc_now(), 1, :hour)) == []
    assert {:cancel, _reason} = perform_job(DeliverBroadcast, %{"broadcast_id" => broadcast.id})

    delivery = Repo.get_by!(Delivery, broadcast_id: broadcast.id)
    assert delivery.recipient_email == subscriber.email
    assert delivery.status == "pending"
  end

  test "sends only from, and takes replies only at, the configured addresses" do
    {audience, _subscriber} = audience_with_subscriber!()
    attrs = %{"subject" => "Update", "body_markdown" => "Hello."}

    for field <- ~w(from_email reply_to_email),
        address <- ~w(pedro@tuist.dev contact@tuist.dev.evil.example contact@tuist.dev,x@evil.example) do
      assert {:error, changeset} = Broadcasts.queue_broadcast(audience, Map.put(attrs, field, address))
      assert ["must be contact@tuist.dev"] = errors_on(changeset)[String.to_existing_atom(field)]
    end

    refute_enqueued(worker: DeliverBroadcast)

    assert {:ok, %{from_email: "contact@tuist.dev", reply_to_email: "contact@tuist.dev"}} =
             Broadcasts.queue_broadcast(audience, attrs)

    assert {:ok, %{from_email: "contact@tuist.dev", reply_to_email: nil}} =
             Broadcasts.queue_broadcast(
               audience,
               Map.merge(attrs, %{"from_email" => " contact@tuist.dev ", "reply_to_email" => ""})
             )
  end

  test "sends only once a second person with gtm:write approves" do
    {audience, _subscriber} = audience_with_subscriber!()
    sender = insert_user!(["gtm:write"])
    reader = insert_user!(["gtm:read"])
    approver = insert_user!(["gtm:write"])
    {:ok, broadcast} = Broadcasts.queue_broadcast(audience, %{subject: "Update", body_markdown: "Hello."}, sender)

    for user <- [sender, reader] do
      refute Broadcasts.can_approve?(broadcast, user)
      assert {:error, :not_allowed} = Broadcasts.approve_broadcast(broadcast, user)
    end

    # The caller's copy of the broadcast must not decide who sent it.
    assert {:error, :not_allowed} = Broadcasts.approve_broadcast(%{broadcast | sender_id: approver.id}, sender)
    refute_enqueued(worker: DeliverBroadcast)

    assert {:ok, %{status: "pending"} = approved} = Broadcasts.approve_broadcast(broadcast, approver)
    assert approved.decided_by_id == approver.id
    assert approved.decided_at
    assert [_job] = all_enqueued(worker: DeliverBroadcast)
    assert Repo.get_by!(Activity, action: "gtm_broadcast.approved", target_id: broadcast.id).actor_id == approver.id

    # Decided once: a copy that still looks undecided changes nothing.
    assert {:error, :not_allowed} = Broadcasts.approve_broadcast(broadcast, approver)
    assert {:error, :not_allowed} = Broadcasts.reject_broadcast(broadcast, approver)
    assert [_job] = all_enqueued(worker: DeliverBroadcast)
  end

  test "a rejected broadcast is never sent, and its sender may reject it" do
    {audience, _subscriber} = audience_with_subscriber!()
    sender = insert_user!(["gtm:write"])
    approver = insert_user!(["gtm:write"])
    attrs = %{subject: "Update", body_markdown: "Hello."}

    for user <- [sender, approver] do
      {:ok, broadcast} = Broadcasts.queue_broadcast(audience, attrs, sender)
      assert {:error, :not_allowed} = Broadcasts.reject_broadcast(broadcast, insert_user!(["gtm:read"]))
      assert {:ok, %{status: "rejected"}} = Broadcasts.reject_broadcast(broadcast, user)
      assert {:error, :not_allowed} = Broadcasts.approve_broadcast(broadcast, approver)
      assert {:cancel, _reason} = perform_job(DeliverBroadcast, %{"broadcast_id" => broadcast.id})
    end

    refute_enqueued(worker: DeliverBroadcast)
    assert Broadcasts.list_resumable_broadcasts(DateTime.add(DateTime.utc_now(), 1, :hour)) == []
  end

  test "nobody can approve a broadcast whose sender is unknown" do
    {audience, _subscriber} = audience_with_subscriber!()
    {:ok, broadcast} = Broadcasts.queue_broadcast(audience, %{subject: "Update", body_markdown: "Hello."})
    approver = insert_user!(["gtm:write"])

    assert {:error, :not_allowed} = Broadcasts.approve_broadcast(broadcast, approver)
    assert {:ok, %{status: "rejected"}} = Broadcasts.reject_broadcast(broadcast, approver)
  end

  test "rejects a broadcast when the audience has no active recipients" do
    audience = insert_audience!()

    assert {:error, changeset} =
             Broadcasts.queue_broadcast(audience, %{subject: "Nobody", body_markdown: "Hello"})

    assert "has no subscribed recipients" in errors_on(changeset).audience_id
  end

  test "audits a direct delivery without an audience or a dashboard path" do
    delivery =
      %Delivery{}
      |> Delivery.changeset(%{
        kind: "direct",
        recipient_email: "direct-#{System.unique_integer([:positive])}@example.com",
        subject: "Your pricing is changing",
        status: "pending"
      })
      |> Repo.insert!()

    assert {:ok, _updated} =
             Broadcasts.update_delivery(delivery, %{
               status: "delivered",
               provider_message_id: "<message@mail.tuist.dev>"
             })

    activity = Repo.get_by!(Activity, action: "gtm_delivery.delivered", target_id: delivery.id)

    assert Map.fetch!(activity.metadata, "audience_id") == nil
    assert Map.fetch!(activity.metadata, "broadcast_id") == nil
    assert Map.fetch!(activity.metadata, "error") == nil
    assert activity.metadata["kind"] == "direct"

    refute Map.has_key?(activity.metadata, "path")
    assert is_nil(Audit.serialize(activity).target.path)
  end

  defp audience_with_subscriber! do
    audience = insert_audience!()

    subscriber =
      %Subscriber{}
      |> Subscriber.changeset(%{email: "broadcast@example.com", source: "test", status: "subscribed"})
      |> Repo.insert!()

    {:ok, _membership} = Audiences.add_subscriber(audience, subscriber)
    {audience, subscriber}
  end

  defp insert_user!(scopes) do
    unique = System.unique_integer([:positive])
    user = Repo.insert!(User.changeset(%User{}, %{email: "broadcast-#{unique}@tuist.dev", name: "User #{unique}"}))
    AtlasWeb.ConnCase.assign_role_or_scopes(user, nil, scopes)
    user
  end

  defp insert_audience! do
    %Audience{}
    |> Audience.changeset(%{name: "Digest", slug: "digest"})
    |> Repo.insert!()
  end
end
