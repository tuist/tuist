defmodule Atlas.GTM.PaidHistory do
  @moduledoc """
  Complete Stripe invoice-history snapshots, keyed by the exact Tuist Stripe
  customer ID, never a company-name match. Only a fully paginated successful
  read replaces a snapshot. A failed refresh preserves the last observation.

  First paid means the earliest positive paid invoice, using Stripe's paid_at,
  not subscription insertion or invoice creation. This is settlement evidence,
  not net revenue: refunds, tax, credits and non-Stripe contracts are not modeled.
  Out-of-band settlements make first-payment coverage unknown.
  """
  use Atlas.Schema

  import Ecto.Query

  alias Atlas.Audit
  alias Atlas.Repo
  alias Atlas.Stripe

  schema "acquisition_paid_histories" do
    field :customer_id, :string
    field :first_paid_at, :utc_datetime
    field :first_invoice_id, :string
    field :offline_payment, :boolean, default: false
    field :observed_at, :utc_datetime
  end

  def retain_customers(customer_ids) do
    {count, _} = Repo.delete_all(from h in __MODULE__, where: h.customer_id not in ^customer_ids)

    if count > 0 do
      Audit.record("acquisition.payment_histories_pruned", %{
        interface: "worker",
        metadata: %{count: count, dashboard_path: "/commercial/gtm/acquisition"}
      })
    end

    :ok
  end

  def sync(customer_id) when is_binary(customer_id) do
    with {:ok, invoices} <- pages(customer_id, nil, [], 0) do
      paid = Enum.filter(invoices, &(&1.status == "paid" and is_integer(&1.amount_paid) and &1.amount_paid > 0))

      if Enum.any?(invoices, &invalid_paid?/1) do
        {:error, :incomplete_payment_evidence}
      else
        first = paid |> Enum.sort_by(&{&1.paid_at, &1.id}) |> List.first()

        attrs = %{
          customer_id: customer_id,
          first_paid_at: if(first, do: DateTime.from_unix!(first.paid_at)),
          first_invoice_id: if(first, do: first.id),
          offline_payment: Enum.any?(paid, &(&1.paid_out_of_band == true)),
          observed_at: DateTime.truncate(DateTime.utc_now(), :second)
        }

        Repo.insert_all(__MODULE__, [Map.put(attrs, :id, Atlas.UUIDv7.generate())],
          conflict_target: [:customer_id],
          on_conflict: {:replace, [:first_paid_at, :first_invoice_id, :offline_payment, :observed_at]}
        )

        Audit.record("acquisition.payment_history_synced", %{
          interface: "worker",
          target_type: "stripe_customer",
          target_id: customer_id,
          metadata: %{invoice_count: length(invoices), dashboard_path: "/commercial/gtm/acquisition"}
        })

        :ok
      end
    end
  end

  defp invalid_paid?(%{status: "paid", amount_paid: amount, paid_at: at, paid_out_of_band: offline}),
    do: not is_integer(amount) or (amount > 0 and (not is_integer(at) or not is_boolean(offline)))

  defp invalid_paid?(_invoice), do: false

  # A cap is an error, never a partial first-payment result.
  defp pages(_customer, _cursor, _acc, 100), do: {:error, :history_too_large}

  defp pages(customer, cursor, acc, n) do
    case Stripe.list_invoices_page(customer: customer, after: cursor, limit: 100) do
      {:ok, %{invoices: invoices, has_more: false}} ->
        {:ok, acc ++ invoices}

      {:ok, %{invoices: invoices, has_more: true}} when invoices != [] ->
        next = List.last(invoices).id
        if next == cursor, do: {:error, :invalid_cursor}, else: pages(customer, next, acc ++ invoices, n + 1)

      :disabled ->
        {:error, :not_configured}

      {:error, reason} ->
        {:error, reason}

      _ ->
        {:error, :incomplete_history}
    end
  end
end
