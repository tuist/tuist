defmodule Tuist.Billing do
  @moduledoc """
  A module for operations related to billing.
  """
  use Gettext, backend: TuistWeb.Gettext

  import Ecto.Query, only: [from: 2]

  alias Tuist.Accounts
  alias Tuist.Accounts.Account
  alias Tuist.Billing.Card
  alias Tuist.Billing.Customer
  alias Tuist.Billing.PaymentFailedNotifications
  alias Tuist.Billing.PaymentMethod
  alias Tuist.Billing.Subscription
  alias Tuist.Billing.TokenUsage
  alias Tuist.Billing.UsagePricing
  alias Tuist.Billing.Workers.CancelSubscriptionWorker
  alias Tuist.RemoteExecution.Usage, as: RemoteExecutionUsage
  alias Tuist.Repo
  alias Tuist.Runners.Billing, as: RunnerBilling
  alias Tuist.Runners.CacheVolumeBilling
  alias Tuist.Runners.Concurrency, as: RunnerConcurrency
  alias Tuist.Runners.Trials
  alias Tuist.Sandboxes.Concurrency, as: SandboxConcurrency
  alias Tuist.Sandboxes.Pricing, as: SandboxPricing

  # Unfortunately, this data can't be obtained and cached
  # from the Stripe's API, so we have to make sure it's in sync
  # with the values on Stripe.
  @usage_meter_event_names ["cache_egress_megabytes", "cache_requests", "passing_test_cases"]

  # The statuses whose subscription the account keeps its plan through.
  # `past_due` is a renewal Stripe failed to charge and is still retrying, so
  # the customer has not lost anything yet. Once Stripe stops retrying it
  # moves the subscription to `unpaid` or `canceled`, and the plan goes with
  # it. `incomplete` never reached a first payment and `paused` is a trial
  # that ended without one, so neither carries a plan either.
  @live_subscription_statuses ~w(active trialing past_due)

  # Stripe's longest invoice finalization grace period is 72 hours.
  @runner_price_swap_lookback_days 4

  # The statuses whose subscription has an invoice the customer still owes.
  # Opening a new Checkout for such an account would create a second
  # subscription beside the one that owes, so it is sent to settle instead.
  @outstanding_subscription_statuses ~w(past_due unpaid)

  # Terminal in Stripe: a subscription in either never changes again.
  @ended_subscription_statuses ~w(canceled incomplete_expired)

  def get_plans do
    [
      %{
        id: :air,
        name: dgettext("dashboard_account", "Air"),
        popular: true,
        description: dgettext("dashboard_account", "Get started with no credit card required—try with no commitment."),
        price: dgettext("dashboard_account", "Free"),
        cta: {:primary, dgettext("dashboard_account", "Get started"), Tuist.Environment.get_url(:get_started)},
        features: [
          {dgettext("dashboard_account", "Generous free monthly tier"),
           dgettext("dashboard_account", "Usage capped at free tier limits")},
          {dgettext("dashboard_account", "Like, totally free"),
           dgettext("dashboard_account", "All features, no credit card required")},
          {dgettext("dashboard_account", "Community support"),
           dgettext("dashboard_account", "Support via community forum")}
        ],
        badges: [
          dgettext("dashboard_account", "No credit card required")
        ]
      },
      %{
        id: :pro,
        name: dgettext("dashboard_account", "Pro"),
        popular: false,
        description: dgettext("dashboard_account", "Usage-based pricing after free tier."),
        price: dgettext("dashboard_account", "$0"),
        price_frequency: dgettext("dashboard_account", "and up"),
        cta: {:secondary, dgettext("dashboard_account", "Get started"), Tuist.Environment.get_url(:get_started)},
        features: [
          {dgettext("dashboard_account", "Generous base price"),
           dgettext("dashboard_account", "Pay nothing if below free tier limits")},
          {dgettext("dashboard_account", "Usage-based pricing"),
           dgettext("dashboard_account", "Pay only for what you use per feature")},
          {dgettext("dashboard_account", "Standard support"), dgettext("dashboard_account", "Via Slack and email")}
        ],
        badges: [
          dgettext("dashboard_account", "Unlimited projects")
        ]
      },
      %{
        id: :enterprise,
        name: dgettext("dashboard_account", "Enterprise"),
        popular: false,
        description: dgettext("dashboard_account", "Create your plan or self-host your instance."),
        price: dgettext("dashboard_account", "Custom"),
        cta: {:secondary, dgettext("dashboard_account", "Contact sales"), "mailto:contact@tuist.dev"},
        features: [
          {dgettext("dashboard_account", "Custom terms"),
           dgettext("dashboard_account", "Tailored agreements to meet your specific needs")},
          {dgettext("dashboard_account", "On-premise"),
           dgettext("dashboard_account", "Self-host your instance of Tuist")},
          {dgettext("dashboard_account", "Priority support"), dgettext("dashboard_account", "Via shared Slack channel")}
        ],
        badges: []
      }
    ]
  end

  def create_customer(%{name: name, email: email}) do
    {:ok, customer} = Stripe.Customer.create(%{name: name, email: email})
    customer.id
  end

  def create_session(customer) do
    {:ok, session} = Stripe.BillingPortal.Session.create(%{customer: customer})
    session
  end

  @doc """
  Snapshots every meter value for one customer and one immutable
  half-open billing period `[period_start, period_end)`. The caller
  can enqueue each returned value as an independent Stripe reporting
  job without recalculating usage when that job retries.

  Reports the cache egress, cache request, and passing test case meters
  that exist in Stripe, plus the language model, runner compute (with
  remote execution and sandboxes), and cache volume storage meters.
  """
  def customer_meter_values(
        %Account{customer_id: customer_id, id: account_id} = account,
        %DateTime{} = period_start,
        %DateTime{} = period_end,
        opts \\ []
      ) do
    usage_values =
      account
      |> UsagePricing.meter_values(period_start, period_end)
      |> Enum.filter(&usage_meter_provisioned?(&1.event_name))

    language_model_values =
      if Keyword.get(opts, :include_qa, false) do
        {input_tokens, output_tokens} = customer_llm_token_usage(customer_id, period_start, period_end)

        [
          %{event_name: "llm_input_token", value: input_tokens},
          %{event_name: "llm_output_token", value: output_tokens}
        ]
      else
        []
      end

    # Only report a platform's runner meter once that Meter exists in
    # Stripe. During the staged rollout `stripe.prices.runners` is empty,
    # so neither Meter exists yet, and reporting to an unprovisioned meter
    # just errors the job and adds Sentry noise. Each platform turns on
    # independently, the moment its key lands in config.
    # Remote execution rides on the Linux meter and sandboxes on their
    # platform's, so their time is part of that platform's value rather
    # than a meter of its own.
    runner_values =
      account_id
      |> RemoteExecutionUsage.metered_units_by_platform(period_start, period_end)
      |> Enum.map(fn usage ->
        %{event_name: RunnerBilling.meter_event_name(usage.platform), value: usage.total_units}
      end)
      |> Enum.filter(&runner_meter_provisioned?(&1.event_name))

    # Cache volume storage is a runner Price, so a runner trial leaves it
    # off the subscription like the compute Prices, and it turns on the
    # same way once its key is in `stripe.prices.runners`.
    storage_values =
      if runner_meter_provisioned?(CacheVolumeBilling.meter_event_name()) do
        [
          %{
            event_name: CacheVolumeBilling.meter_event_name(),
            value: CacheVolumeBilling.billable_meter_value(account, period_start, period_end)
          }
        ]
      else
        []
      end

    # Drop zero-value meters uniformly so an idle customer fans out no
    # Stripe reporting jobs at all, rather than one no-op POST per meter.
    Enum.reject(usage_values ++ language_model_values ++ runner_values ++ storage_values, &(&1.value == 0))
  end

  # A platform reports as soon as its Meter exists in Stripe, which the
  # presence of its key in `stripe.prices.runners` declares. The value is
  # the Price id, and an empty one is the deliberate reporting-only state:
  # usage accrues on the Meter where it can be inspected, while
  # `runner_subscription_items/1` and `configured_runner_price_ids/0` both
  # skip empty ids, so no subscription ever carries the item and nothing
  # can be charged. Filling the id in is what turns billing on.
  defp usage_meter_provisioned?(event_name) do
    (Tuist.Environment.stripe_prices() || %{})
    |> Map.get("usage_meters", %{})
    |> Map.has_key?(event_name)
  end

  defp runner_meter_provisioned?(event_name) do
    (Tuist.Environment.stripe_prices() || %{})
    |> Map.get("runners", %{})
    |> Map.has_key?(event_name)
  end

  @doc """
  Half-open reporting windows covering `[period_start, period_end)`,
  split at every service-period boundary that falls inside it.

  A meter event carries a single timestamp, so a UTC-day aggregate that
  straddles a boundary would have to be attributed entirely to one side
  of it. Splitting first means every event we send lies wholly within one
  service period, and the value reported is exactly the usage that period
  earned.

  Two kinds of boundary can land inside a one-day window:

    * a renewal, which opens a new cycle (`current_period_start`)
    * the end of service, either already reached (`ended_at`) or
      scheduled by `cancel_at_period_end` (`cancel_at`)

  The cancellation end matters most. Usage on the final day would
  otherwise be stamped near the end of the UTC day — after the
  subscription ended — and miss the final invoice, with no following
  invoice to catch it. Splitting at that instant puts the pre-cancellation
  portion inside the final period.

  Boundary discovery therefore looks at the account's most recent
  subscription regardless of status: at `cancel_at_period_end` the local
  row is no longer active or trialing, yet its final cycle is exactly the
  one being reported.

  The end of a runner trial is a boundary for the same reason. It adds
  the runner item part-way through a day, and an unsplit day is stamped
  after that item exists, so Stripe bills the whole day including the
  minutes the trial still covered. See `trial_boundaries/1`.

  Returns `{:ok, windows}`, or `{:error, reason}` when Stripe cannot be
  reached. An unknown boundary is not the same as no boundary: on a
  renewal or cancellation day, treating it as none would permanently
  snapshot an unsplit value and attribute the earlier portion to the wrong
  period. The caller retries instead. An account with no subscription at
  all is not an error — it has nothing to invoice against, and the whole
  window is reported as one.
  """
  def usage_windows(%Account{} = account, %DateTime{} = period_start, %DateTime{} = period_end) do
    case service_period_boundaries(account) do
      {:ok, boundaries} ->
        {:ok, split_window(period_start, period_end, boundaries ++ trial_boundaries(account))}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # A runner trial ends by adding the runner item to the subscription
  # mid-day. The day's usage is reported as a single event stamped at the
  # day's end, which postdates the item, so Stripe invoices the whole day
  # — including the minutes the trial was still covering when they ran.
  # Cutting the day here gives those minutes an event of their own,
  # stamped before the item existed, which is what makes the guarantee in
  # `Tuist.Runners.Trials` hold on the day a trial ends and not only on
  # the days before it.
  #
  # Read locally rather than from Stripe: it is our own record of when
  # the account stopped being on a trial, and the subscription carries no
  # trace of when its runner item was added.
  #
  # Like the Stripe boundaries beside it, this one is read live and can
  # move: restarting a trial clears the end and cancelling again stamps a
  # new one, just as a renewal moves `current_period_start`. Re-reporting
  # a day whose boundaries have since moved therefore splits it
  # differently from the original run, and since the meter identifier is
  # derived from the window, Stripe reads the result as new usage rather
  # than as a retry. That belongs to every boundary here rather than to
  # this one, and closing it means recording the windows a reporting run
  # used instead of recomputing them.
  defp trial_boundaries(%Account{runner_trial_ended_at: nil}), do: []
  defp trial_boundaries(%Account{runner_trial_ended_at: ended_at}), do: [ended_at]

  defp split_window(period_start, period_end, boundaries) do
    cuts =
      boundaries
      |> Enum.filter(&(DateTime.after?(&1, period_start) and DateTime.before?(&1, period_end)))
      |> Enum.uniq_by(&DateTime.to_unix(&1, :microsecond))
      |> Enum.sort(DateTime)

    Enum.zip([period_start | cuts], cuts ++ [period_end])
  end

  defp service_period_boundaries(%Account{} = account) do
    case latest_subscription_for_boundaries(account) do
      %Subscription{subscription_id: subscription_id} when is_binary(subscription_id) ->
        case Stripe.Subscription.retrieve(subscription_id) do
          {:ok, stripe_subscription} -> {:ok, boundaries_from_stripe(stripe_subscription)}
          {:error, reason} -> {:error, reason}
        end

      _ ->
        {:ok, []}
    end
  end

  # `cancel_at` is what `cancel_at_period_end` schedules, and `ended_at` is
  # what Stripe stamps once the subscription actually ends; taking both
  # covers the day before and the day after the cancellation lands.
  defp boundaries_from_stripe(stripe_subscription) do
    [:current_period_start, :cancel_at, :ended_at]
    |> Enum.map(&Map.get(stripe_subscription, &1))
    |> Enum.filter(&is_integer/1)
    |> Enum.map(&DateTime.from_unix!/1)
  end

  defp latest_subscription_for_boundaries(%Account{} = account) do
    Repo.one(
      from(s in Subscription,
        where: s.account_id == ^account.id,
        order_by: [desc: s.inserted_at, desc: s.id],
        limit: 1
      )
    )
  end

  @doc """
  Reports one previously-snapshotted value to Stripe. The event
  identifier and request idempotency key both include the parent
  period, so a retried child job reports the same value under the same
  identifier and Stripe deduplicates it rather than double-counting.

  The event is stamped just inside the end of its own usage window, so
  Stripe attributes it to the service period the usage actually
  happened in. Letting Stripe default the timestamp to ingestion time
  would move a day of usage into whichever period happened to be open
  when the job ran, which breaks down at a renewal, at a mid-cycle
  price change, and worst of all at `cancel_at_period_end`, where there
  is no following invoice for the shifted usage to land on.

  This makes the reporting delay matter: an event stamped inside a
  period that has already finalized is never billed. `usage_windows/3`
  keeps each event inside one period, and Stripe's invoice
  finalization grace period (Billing settings, up to 72 hours) has to
  cover the gap between period close and this daily job.

  `reported_at` is the instant the reporting work was enqueued, not the
  current time. It must be identical on every attempt: the idempotency
  key covers the customer, meter, and period, and Stripe rejects a reused
  key whose parameters changed.

  Returns `{:ok, :already_reported}` when Stripe rejects the event as a
  duplicate, so the caller treats it as delivered instead of retrying.
  """
  def report_meter_event(
        customer_id,
        event_name,
        value,
        %DateTime{} = period_start,
        %DateTime{} = period_end,
        %DateTime{} = reported_at
      )
      when is_binary(customer_id) and is_binary(event_name) and is_integer(value) and value >= 0 do
    identifier =
      "#{customer_id}-#{event_name}-#{DateTime.to_unix(period_start)}-#{DateTime.to_unix(period_end)}"

    []
    |> Stripe.Request.new_request(%{"Idempotency-Key" => identifier})
    |> Stripe.Request.put_endpoint(Stripe.OpenApi.Path.replace_path_params("/v1/billing/meter_events", [], []))
    |> Stripe.Request.put_params(%{
      event_name: event_name,
      identifier: identifier,
      timestamp: DateTime.to_unix(usage_timestamp(period_start, period_end, reported_at)),
      payload: %{
        value: value,
        stripe_customer_id: customer_id
      }
    })
    |> Stripe.Request.put_method(:post)
    |> Stripe.Request.make_request()
    |> resolve_duplicate()
  end

  # A rejected duplicate means Stripe already has this exact event, which
  # is the outcome we wanted. Retrying it would only burn attempts and,
  # once the dedup window lapses, risk landing a second copy. Stripe
  # doesn't document a stable error code for this, so match on the
  # identifier-conflict shape and let anything else stay an error.
  defp resolve_duplicate({:error, %Stripe.Error{code: code, message: message} = error})
       when code in [:invalid_request_error, :conflict, :bad_request] do
    if is_binary(message) and String.contains?(message, "identifier") and
         String.contains?(String.downcase(message), ["already", "duplicate"]) do
      {:ok, :already_reported}
    else
      {:error, error}
    end
  end

  defp resolve_duplicate(result), do: result

  # The window is half-open, so `period_end` itself belongs to the next
  # service period. Stamp one second earlier to stay inside this one,
  # clamping up to `period_start` for windows shorter than a second.
  #
  # Also never stamp in the future: Stripe rejects a future-dated meter
  # event outright. A window can still be open when it is reported —
  # reporting the current day rather than waiting for the nightly run, or
  # backfilling a period that has not closed — and `period_end - 1s` is
  # then still ahead of `reported_at`. Clamping keeps the event inside the
  # same service period, so attribution is unchanged.
  #
  # `reported_at` has to be stable across retries rather than read from
  # the clock here. The idempotency key covers the customer, meter, and
  # period, so two attempts that sent different timestamps under it would
  # be rejected as reusing a key with changed parameters. The caller
  # passes an instant fixed when the work was first enqueued.
  defp usage_timestamp(period_start, period_end, reported_at) do
    candidate = DateTime.add(period_end, -1, :second)
    timestamp = if DateTime.after?(candidate, reported_at), do: reported_at, else: candidate

    if DateTime.before?(timestamp, period_start), do: period_start, else: timestamp
  end

  # A live subscription, `past_due` included, is changed in place, so it can
  # never end up with a second one. Without one, a Checkout would open a new
  # subscription beside an `unpaid` one that still owes, so that account is
  # sent to settle the open invoice instead.
  def update_plan(%{account: %Account{} = account} = params) do
    current_subscription = get_current_active_subscription(account)

    case is_nil(current_subscription) and outstanding_payment_url(account) do
      url when is_binary(url) -> {:ok, {:external_redirect, url}}
      _ -> change_plan(params, current_subscription)
    end
  end

  # Air is the free tier, and a free account carries no subscription. Moving a
  # Pro subscription onto Air's $0 Prices left it renewing into a $0 invoice
  # every month, so a downgrade cancels it at the end of the period instead.
  # The account keeps Pro until then, and the period closes on a regular cycle
  # invoice, so late-reported usage, collection, and retries all behave as on
  # any other renewal. An account with an open invoice settles it first, since
  # a cancelled subscription stops Stripe collecting it.
  #
  # Only Pro offers a downgrade. Any other plan, or none, is left as it is.
  defp change_plan(%{plan: :air, account: %Account{} = account}, %Subscription{plan: :pro} = subscription) do
    case open_invoice(account.customer_id) do
      {:ok, nil} ->
        {:ok, stripe_subscription} = cancel_subscription_at_period_end(subscription)
        on_subscription_change(stripe_subscription)

      {:ok, _invoice} ->
        {:ok, {:external_redirect, payment_settlement_url(account, subscription)}}
    end
  end

  defp change_plan(%{plan: :air}, _current_subscription), do: :ok

  # Keeping Pro withdraws a pending downgrade. Only the flag changes: swapping
  # the items for the same Prices would drop the usage they accrued.
  defp change_plan(%{plan: :pro}, %Subscription{plan: :pro, cancel_at_period_end: true} = subscription) do
    {:ok, stripe_subscription} =
      Stripe.Subscription.update(subscription.subscription_id, %{cancel_at_period_end: false})

    on_subscription_change(stripe_subscription)
  end

  defp change_plan(%{plan: plan, account: %Account{} = account, success_url: success_url}, current_subscription) do
    customer_id = account.customer_id

    subscription_items = get_subscription_items(to_string(plan), account)

    if is_nil(current_subscription) do
      {:ok, session} =
        Stripe.Checkout.Session.create(%{
          success_url: success_url,
          line_items: subscription_items,
          mode: "subscription",
          customer: customer_id
        })

      {:ok, {:external_redirect, session.url}}
    else
      {:ok, stripe_subscription} =
        Stripe.Subscription.retrieve(current_subscription.subscription_id)

      # A plan change keeps the subscription, so it also withdraws any
      # cancellation scheduled for the end of the period.
      {:ok, _} =
        Stripe.Subscription.update(current_subscription.subscription_id, %{
          items: reconcile_subscription_items(stripe_subscription, subscription_items),
          cancel_at_period_end: false
        })

      :ok
    end
  end

  # A plan change replaces the plan's own items wholesale, but runner items
  # must survive it untouched. In Stripe's classic billing mode, deleting a
  # metered item stops the eventual invoice from reflecting the usage that
  # accrued on it, and a freshly added metered item only captures usage from
  # the moment it was added. Since runner Prices are plan-independent and
  # usually unchanged by the plan change, deleting and re-adding them would
  # silently discard the runner usage already accrued this cycle.
  #
  # So: keep every existing item whose Price is a runner Price, current or
  # retired, delete the rest, and add only the runner Prices whose meter no
  # kept item bills yet. Kept items keep their Stripe item IDs and their
  # accrued usage across the change, and an item still on a retired Price
  # is not joined by a second item billing the same meter.
  defp reconcile_subscription_items(stripe_subscription, subscription_items) do
    meters = runner_price_meters()

    {retained, replaced} =
      Enum.split_with(stripe_subscription.items.data, fn item ->
        Map.has_key?(meters, subscription_item_price_id(item))
      end)

    retained_meters = MapSet.new(retained, &Map.fetch!(meters, subscription_item_price_id(&1)))

    deletions = Enum.map(replaced, &%{id: &1.id, deleted: true})

    additions =
      Enum.reject(subscription_items, fn item ->
        MapSet.member?(retained_meters, Map.get(meters, Map.get(item, :price)))
      end)

    deletions ++ additions
  end

  defp subscription_item_price_id(%{price: %{id: price_id}}) when is_binary(price_id), do: price_id
  defp subscription_item_price_id(_item), do: nil

  defp configured_runner_price_ids do
    runner_price_meters() |> Map.keys() |> MapSet.new()
  end

  # Every runner Price a subscription item can carry, current or retired,
  # mapped to the meter it bills. A Price is retired by moving its id from
  # `stripe.prices.runners` to the list under its meter in
  # `stripe.prices.retired_runners` when a new Price replaces it. Items on
  # it stay runner items until `migrate_retired_runner_prices/1` moves
  # them, so nothing deletes one mid-period or adds a second item for the
  # same meter beside it, which would bill that meter twice.
  defp runner_price_meters do
    prices = Tuist.Environment.stripe_prices() || %{}

    retired =
      for {meter, price_ids} <- Map.get(prices, "retired_runners", %{}),
          price_id <- List.wrap(price_ids),
          do: {price_id, meter}

    current = Enum.map(Map.get(prices, "runners", %{}), fn {meter, price_id} -> {price_id, meter} end)

    (retired ++ current)
    |> Enum.filter(fn {price_id, _meter} -> is_binary(price_id) and price_id != "" end)
    |> Map.new()
  end

  defp get_subscription_items(plan, account) do
    available_prices = Tuist.Environment.stripe_prices()

    usage_prices =
      plan
      |> usage_price_ids(available_prices)
      |> Enum.map(&%{price: &1})

    flat_prices =
      available_prices[plan]["flat_monthly"]
      |> List.wrap()
      |> Enum.map(&%{price: &1, quantity: 1})
      |> Enum.take(1)

    usage_prices ++ runner_subscription_items(available_prices, account) ++ flat_prices
  end

  # A Pro subscription carries a Price per usage meter. Air is the free tier,
  # gated on the same meters rather than billed on them, so it keeps its own
  # usage Price, as does Pro in an environment without a Price for every
  # meter, such as one without Stripe meters configured.
  defp usage_price_ids("pro", available_prices) do
    case usage_meter_price_ids() do
      [] -> List.wrap(available_prices["pro"]["usage"])
      price_ids -> price_ids
    end
  end

  defp usage_price_ids(plan, available_prices), do: List.wrap(available_prices[plan]["usage"])

  @doc """
  Creates or switches the subscription to enterprise with
  `collection_method: send_invoice`, so the customer is invoice-billed and no
  card/Stripe Checkout redirect is required.

  When `params` contains billing details (`:name`, `:billing_email`,
  `:address`), the Stripe customer is updated first. Callers that already
  have a customer with those details on file can pass `%{}`.

  Always monthly. Enterprise terms are invoiced off to the side rather
  than through this subscription, so a yearly cadence bought nothing and
  billed runner usage a year in arrears.
  """
  def upgrade_to_enterprise(%Account{} = account, params) do
    account = Accounts.create_customer_when_absent(account)

    if Map.has_key?(params, :address) do
      {:ok, _customer} =
        Stripe.Customer.update(account.customer_id, %{
          name: params.name,
          email: params.billing_email,
          address: params.address
        })
    end

    subscription_items = enterprise_subscription_items(account)
    current_subscription = get_current_active_subscription(account)

    stripe_sub =
      if is_nil(current_subscription) do
        {:ok, sub} =
          Stripe.Subscription.create(%{
            customer: account.customer_id,
            items: subscription_items,
            collection_method: "send_invoice",
            days_until_due: Map.get(params, :days_until_due, 30)
          })

        sub
      else
        {:ok, current_stripe_sub} = Stripe.Subscription.retrieve(current_subscription.subscription_id)

        {:ok, sub} =
          Stripe.Subscription.update(current_subscription.subscription_id, %{
            items: reconcile_subscription_items(current_stripe_sub, subscription_items),
            cancel_at_period_end: false,
            collection_method: "send_invoice",
            days_until_due: Map.get(params, :days_until_due, 30)
          })

        sub
      end

    on_subscription_change(stripe_sub)
    {:ok, stripe_sub}
  end

  @doc """
  Recreates `account`'s live Enterprise subscription in USD.

  Stripe pins a subscription, and through it the customer, to one currency,
  and the runner Prices exist only in USD, so an Enterprise subscription
  created in EUR cannot carry them. Its currency cannot be changed in place:
  the subscription is cancelled, without proration or a final invoice, and
  replaced on the same customer by the Enterprise items
  `upgrade_to_enterprise/2` would create, in USD, with the same collection
  method and renewing on the old period end.

  Meant for the $0 subscriptions whose contract is invoiced outside Stripe:
  one carrying a metered item or a seat quantity, or whose customer has an
  open invoice, is refused, since cancelling it would drop what it bills.
  When Stripe refuses the new subscription, the old one is recreated with its
  items, so the account keeps its plan. Both changes are synced right away
  rather than left to the webhooks, so the account is off Enterprise only
  between the two Stripe calls.
  """
  def switch_enterprise_subscription_to_usd(%Account{} = account, %Subscription{subscription_id: subscription_id}) do
    with {:ok, old} <- Stripe.Subscription.retrieve(subscription_id),
         :ok <- usd_switchable(old),
         items = enterprise_subscription_items(account, "usd"),
         true <- Enum.all?(items, &price_currency_matches?(&1.price, "usd")) || {:error, :usd_prices_missing},
         {:ok, cancelled} <- Stripe.Subscription.cancel(old.id, %{invoice_now: false, prorate: false}) do
      on_subscription_change(cancelled)

      case Stripe.Subscription.create(replacement_subscription_params(old, items)) do
        {:ok, replacement} ->
          on_subscription_change(replacement)
          {:ok, replacement}

        {:error, error} ->
          restored_items = Enum.map(old.items.data, &schedule_phase_item/1)
          {:ok, restored} = Stripe.Subscription.create(replacement_subscription_params(old, restored_items))
          on_subscription_change(restored)
          {:error, error}
      end
    end
  end

  defp usd_switchable(%{currency: "usd"}), do: {:error, :already_usd}

  defp usd_switchable(subscription) do
    billable =
      Enum.any?(subscription.items.data, fn item ->
        item.price.recurring.usage_type == "metered" or (item.quantity || 0) > 0
      end)

    cond do
      billable -> {:error, :billable_subscription}
      open_invoice(subscription.customer) != {:ok, nil} -> {:error, :open_invoice}
      true -> :ok
    end
  end

  # Newer Stripe API versions report the period on the items instead.
  defp subscription_period_end(subscription) do
    Map.get(subscription, :current_period_end) ||
      Enum.find_value(subscription.items.data, &Map.get(&1, :current_period_end))
  end

  defp replacement_subscription_params(old, items) do
    params = %{
      customer: old.customer,
      items: items,
      collection_method: old.collection_method,
      billing_cycle_anchor: subscription_period_end(old),
      proration_behavior: "none"
    }

    if old.collection_method == "send_invoice",
      do: Map.put(params, :days_until_due, old.days_until_due || 30),
      else: params
  end

  @doc """
  Moves `subscription` onto the Pro plan at `starts_at`, through a Stripe
  subscription schedule, so a customer can agree today to be billed from a
  later date.

  The schedule keeps the subscription's items until `starts_at`, then swaps
  them for the Pro items `update_plan/1` would put on it, starts a new billing
  cycle there and charges the customer's default payment method from then on.
  Proration is off: the old phase is not settled. Its metered items, if any,
  stop counting usage at the swap, so the swap is meant for subscriptions
  without metered usage of their own, such as a $0 Enterprise one. After the
  switch the schedule releases the subscription, which then renews as Pro.

  When Stripe refuses the phases, the schedule it created is released again,
  so the subscription is left as it was.
  """
  def schedule_pro_plan(%Account{} = account, %Subscription{} = subscription, %DateTime{} = starts_at) do
    with {:ok, schedule} <- Stripe.SubscriptionSchedule.create(%{from_subscription: subscription.subscription_id}) do
      [current_phase | _] = schedule.phases

      phases = [
        %{
          items: Enum.map(current_phase.items, &schedule_phase_item/1),
          start_date: current_phase.start_date,
          end_date: DateTime.to_unix(starts_at)
        },
        %{
          items: get_subscription_items("pro", account),
          billing_cycle_anchor: "phase_start",
          proration_behavior: "none",
          collection_method: "charge_automatically"
        }
      ]

      case Stripe.SubscriptionSchedule.update(schedule.id, %{phases: phases, end_behavior: "release"}) do
        {:ok, schedule} ->
          {:ok, schedule}

        {:error, reason} ->
          Stripe.SubscriptionSchedule.release(schedule.id)
          {:error, reason}
      end
    end
  end

  # A phase item names its Price by ID, expanded or not, and carries a
  # quantity only when it is licensed.
  defp schedule_phase_item(item) do
    price_id = with %{id: id} <- item.price, do: id

    case Map.get(item, :quantity) do
      nil -> %{price: price_id}
      quantity -> %{price: price_id, quantity: quantity}
    end
  end

  @doc """
  Whether a Stripe customer already has the name, email and address an
  invoice-billed Enterprise subscription needs, so `upgrade_to_enterprise/2`
  can run with `%{}` instead of asking for them.
  """
  def billing_details_complete?(%{address: %{} = address} = customer) do
    Enum.all?(
      [
        Map.get(customer, :name),
        Map.get(customer, :email),
        address.line1,
        address.city,
        address.postal_code,
        address.country
      ],
      &(is_binary(&1) and &1 != "")
    )
  end

  def billing_details_complete?(_customer), do: false

  @doc """
  Puts an account with no live subscription on the open source plan.

  The subscription carries only the open source Prices, both $0. It carries
  no runner or usage meter Prices, so the usage the account reports is never
  invoiced. An account that already has a live subscription is refused
  rather than switched, so a paying plan is never replaced from here.
  """
  def start_open_source_plan(%Account{} = account) do
    if is_nil(get_current_active_subscription(account)) do
      account = Accounts.create_customer_when_absent(account)

      {:ok, stripe_sub} =
        Stripe.Subscription.create(%{
          customer: account.customer_id,
          items: open_source_subscription_items()
        })

      on_subscription_change(stripe_sub)
      {:ok, stripe_sub}
    else
      {:error, :subscription_exists}
    end
  end

  defp open_source_subscription_items do
    prices = Tuist.Environment.stripe_prices()["open_source"]

    Enum.map(List.wrap(prices["flat_monthly"]) ++ List.wrap(prices["usage"]), &%{price: &1})
  end

  # `currency` forces the flat Price's currency, as for a switch away from the
  # one Stripe has pinned on the customer; without it the pinned one is used.
  defp enterprise_subscription_items(account, currency \\ nil) do
    available_prices = Tuist.Environment.stripe_prices()

    usage_prices =
      available_prices["enterprise"]["usage"]
      |> List.wrap()
      |> Enum.map(&%{price: &1})

    runner_prices = runner_subscription_items(available_prices, account)
    fixed_currency_items = usage_prices ++ runner_prices

    flat_prices =
      case List.wrap(available_prices["enterprise"]["flat_monthly"]) do
        [] ->
          []

        [price_id] ->
          [%{price: price_id, quantity: 0}]

        candidates ->
          # Stripe pins a customer's subscriptions to a single currency, so
          # an EUR-priced enterprise item on a USD-pinned customer is
          # rejected ("All items must have pricing in the same currency").
          # Pick the configured price whose currency matches the customer's,
          # or when Stripe has not pinned one yet, the currency the other
          # subscription items already lock the subscription into.
          [
            %{
              price: pick_enterprise_flat_price(candidates, currency, account.customer_id, fixed_currency_items),
              quantity: 0
            }
          ]
      end

    fixed_currency_items ++ flat_prices
  end

  defp pick_enterprise_flat_price(candidates, currency, customer_id, fixed_currency_items) do
    target = currency || customer_currency(customer_id) || currency_of_items(fixed_currency_items)

    case target do
      nil -> hd(candidates)
      currency -> Enum.find(candidates, hd(candidates), &price_currency_matches?(&1, currency))
    end
  end

  defp currency_of_items(items) do
    Enum.find_value(items, fn %{price: price_id} ->
      case Stripe.Price.retrieve(price_id) do
        {:ok, %{currency: c}} when is_binary(c) -> String.downcase(c)
        _ -> nil
      end
    end)
  end

  defp price_currency_matches?(price_id, currency) do
    case Stripe.Price.retrieve(price_id) do
      {:ok, %{currency: c}} when is_binary(c) -> String.downcase(c) == currency
      _ -> false
    end
  end

  defp customer_currency(nil), do: nil

  defp customer_currency(customer_id) do
    case Stripe.Customer.retrieve(customer_id) do
      {:ok, %{currency: currency}} when is_binary(currency) -> String.downcase(currency)
      _ -> nil
    end
  end

  # An account on a runner trial carries no runner item, which is what
  # makes its runner usage unbillable: usage is still metered and still
  # reported gross, but there is nothing on the subscription for Stripe
  # to invoice it against. See `Tuist.Runners.Trials`.
  defp runner_subscription_items(available_prices, account) do
    if Trials.on_trial?(account) do
      []
    else
      configured_runner_prices(available_prices)
    end
  end

  defp configured_runner_prices(available_prices) do
    available_prices
    |> Map.get("runners", %{})
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.flat_map(fn
      {_meter_event_name, price_id} when is_binary(price_id) and price_id != "" -> [%{price: price_id}]
      _ -> []
    end)
  end

  @doc """
  Reconciles `account`'s live subscription so its runner items match its
  trial state: an account on a runner trial carries none, and one off
  trial carries every configured runner Price.

  Called when a trial starts or ends. Idempotent, and a no-op for an
  account with no active subscription — that account picks the items up
  from `get_subscription_items/2` whenever it next gets one.

  Items are added with `proration_behavior: "none"` so ending a trial
  mid-period cannot invoice the usage the trial covered. See
  `Tuist.Runners.Trials`.
  """
  def sync_runner_subscription_items(%Account{} = account) do
    case get_current_active_subscription(account) do
      %Subscription{subscription_id: subscription_id} when is_binary(subscription_id) ->
        with {:ok, stripe_subscription} <- Stripe.Subscription.retrieve(subscription_id) do
          apply_runner_item_changes(subscription_id, stripe_subscription, account)
        end

      _ ->
        {:ok, :no_subscription}
    end
  end

  defp apply_runner_item_changes(subscription_id, stripe_subscription, account) do
    meters = runner_price_meters()

    present = Enum.filter(stripe_subscription.items.data, &Map.has_key?(meters, subscription_item_price_id(&1)))

    changes =
      if Trials.on_trial?(account) do
        Enum.map(present, &%{id: &1.id, deleted: true})
      else
        present_meters = MapSet.new(present, &Map.fetch!(meters, subscription_item_price_id(&1)))

        (Tuist.Environment.stripe_prices() || %{})
        |> configured_runner_prices()
        |> Enum.reject(&MapSet.member?(present_meters, Map.get(meters, &1.price)))
      end

    case changes do
      [] ->
        {:ok, :unchanged}

      changes ->
        # `none` is what makes a trial's minutes free in fact rather than
        # by convention. Stripe's default settles the amount accrued
        # before the change, so adding the runner item mid-period can
        # invoice usage the account ran while it had no runner item at
        # all, which is precisely the usage the trial covered.
        Stripe.Subscription.update(subscription_id, %{items: changes, proration_behavior: "none"})
    end
  end

  @doc """
  The Prices the usage-based meters are billed on, or `[]` while any of them
  is still reporting-only.

  All or nothing: a subscription carrying a Price for some of the meters and
  not the others would charge for part of the usage the pricing quotes.
  """
  def usage_meter_price_ids do
    prices = Map.get(Tuist.Environment.stripe_prices() || %{}, "usage_meters", %{})
    price_ids = Enum.map(@usage_meter_event_names, &Map.get(prices, &1))

    if Enum.all?(price_ids, &(is_binary(&1) and &1 != "")), do: price_ids, else: []
  end

  @doc """
  The account's current billing period as `{start, end}`, or `nil` when
  it has no active subscription or Stripe cannot be reached.

  Callers that need a window to attribute usage to should prefer this
  over the calendar month whenever it is available: Stripe resets
  tiered allowances on the subscription cycle, so a customer whose cycle
  does not start on the first would otherwise be shown a free tier that
  refreshes on a different day from the one they are billed against.

  Returns `nil` rather than raising, because a usage page that cannot
  reach Stripe should fall back to the calendar month rather than fail.

  Read from the boundaries the subscription webhooks mirror onto the row,
  so a page that resolves the period costs Stripe nothing. A row written
  before those columns existed, by a payload that carried no period, or
  by a renewal that has not arrived yet, still asks Stripe once.
  """
  def current_billing_period(%Account{} = account) do
    case get_current_active_subscription(account) do
      nil -> nil
      subscription -> subscription_billing_period(subscription)
    end
  end

  defp subscription_billing_period(subscription) do
    period_start = Map.get(subscription, :current_period_start)
    period_end = Map.get(subscription, :current_period_end)

    if current_period?(period_start, period_end) do
      {period_start, period_end}
    else
      stripe_billing_period(Map.get(subscription, :subscription_id))
    end
  end

  # The row is trusted only while it holds the period that is actually
  # running. Stripe guarantees no ordering for webhooks, so a renewal
  # delivered late, or an older event delivered after a newer one, leaves
  # a closed period behind. Serving that would attribute usage to a cycle
  # already invoiced and would date a runner credit grant into the past,
  # which is worse than the request this exists to avoid.
  defp current_period?(%DateTime{} = period_start, %DateTime{} = period_end) do
    now = DateTime.utc_now()

    not DateTime.before?(now, period_start) and DateTime.before?(now, period_end)
  end

  defp current_period?(_period_start, _period_end), do: false

  defp stripe_billing_period(subscription_id) when is_binary(subscription_id) do
    with {:ok, stripe_subscription} <- Stripe.Subscription.retrieve(subscription_id),
         period_start when is_integer(period_start) <- Map.get(stripe_subscription, :current_period_start),
         period_end when is_integer(period_end) <- Map.get(stripe_subscription, :current_period_end) do
      {DateTime.from_unix!(period_start), DateTime.from_unix!(period_end)}
    else
      _ -> nil
    end
  end

  defp stripe_billing_period(_subscription_id), do: nil

  @doc """
  The `count` most recent billing periods, newest first, as
  `{start, end}` datetimes.

  Derived by stepping the current period back a month at a time rather
  than read from Stripe's invoice history: the anchor day is what makes
  a period, and stepping it reproduces the same bounds without a call
  per period. Accounts with no subscription get calendar months, which
  is the window their allowance follows.
  """
  def recent_billing_periods(%Account{} = account, count) when is_integer(count) and count > 0 do
    {period_start, period_end} = current_billing_period(account) || calendar_month(DateTime.utc_now())

    Enum.map(0..(count - 1), fn months_back ->
      {Timex.shift(period_start, months: -months_back), Timex.shift(period_end, months: -months_back)}
    end)
  end

  defp calendar_month(%DateTime{} = now) do
    period_start = %{now | day: 1, hour: 0, minute: 0, second: 0, microsecond: {0, 6}}

    {period_start, Timex.shift(period_start, months: 1)}
  end

  @doc """
  Flags an active Stripe subscription to cancel at the end of the current
  billing period. The local DB row keeps its `active`/`trialing` status until
  Stripe emits the cancellation event at period end; we don't mark it cancelled
  up-front because the customer still has access.
  """
  def cancel_subscription_at_period_end(%Subscription{} = subscription) do
    Stripe.Subscription.update(subscription.subscription_id, %{cancel_at_period_end: true})
  end

  @doc """
  The jobs that stop the account's subscriptions from renewing once it is
  deleted, to insert in the deletion transaction.
  """
  def cancellation_jobs(%Account{id: account_id}) do
    from(s in Subscription,
      where: s.account_id == ^account_id and s.status not in ^@ended_subscription_statuses,
      select: s.subscription_id
    )
    |> Repo.all()
    |> Enum.map(&CancelSubscriptionWorker.new(%{subscription_id: &1}))
  end

  @doc """
  Cancels the subscription of a deleted account at the end of its billing
  period, as a downgrade does: the last invoice still collects the usage of the
  period. One that already ended, or that Stripe doesn't know, needs nothing.
  """
  def stop_renewal(subscription_id) do
    case Stripe.Subscription.retrieve(subscription_id) do
      {:ok, %{status: status}} when status in @ended_subscription_statuses -> :ok
      {:ok, %{cancel_at_period_end: true}} -> :ok
      {:ok, stripe_subscription} -> cancel_renewal(stripe_subscription)
      {:error, %Stripe.Error{extra: %{http_status: 404}}} -> :ok
      {:error, error} -> {:error, error}
    end
  end

  # Stripe refuses to change the cancellation of a subscription that a schedule
  # (`schedule_pro_plan/3`) still manages.
  defp cancel_renewal(%{id: subscription_id} = stripe_subscription) do
    with {:ok, _} <- release_schedule(Map.get(stripe_subscription, :schedule)),
         {:ok, _} <- Stripe.Subscription.update(subscription_id, %{cancel_at_period_end: true}) do
      :ok
    end
  end

  defp release_schedule(nil), do: {:ok, nil}
  defp release_schedule(%{id: schedule_id}), do: release_schedule(schedule_id)
  defp release_schedule(schedule_id), do: Stripe.SubscriptionSchedule.release(schedule_id)

  @doc """
  One-off cleanup of the Air subscriptions earlier downgrades left behind,
  each of which renews into a $0 invoice every month.

  Cancels each one immediately and without a final invoice, which leaves the
  account where an Air account that never subscribed is. Without `prorate`,
  Stripe discards the metered usage accrued in the current period. Air is the
  free plan and dispatch caps its runner usage at the free allowance, so the
  little that could have been billed is forgiven.

  Only touches a subscription that is still `active` or `trialing` in Stripe,
  has no open invoice, since cancelling stops Stripe from collecting it, and
  carries nothing beyond Air's own Prices and the runner Prices. Anything
  else, such as standing prepaid minutes, is skipped and reported. Local rows
  follow through the subscription webhooks.

  Dry run by default. Run it from a remote console:

      Tuist.Billing.cancel_air_subscriptions()
      Tuist.Billing.cancel_air_subscriptions(dry_run: false)

  Returns one entry per subscription with its `action` and its `result`.
  """
  def cancel_air_subscriptions(opts \\ []) do
    dry_run = Keyword.get(opts, :dry_run, true)

    from(s in Subscription,
      where: s.plan == :air and s.status in ["active", "trialing"],
      order_by: [asc: s.inserted_at]
    )
    |> Repo.all()
    |> Enum.map(fn %Subscription{subscription_id: subscription_id} = subscription ->
      action = air_subscription_cleanup_action(subscription_id)

      result =
        cond do
          action != :cancel -> :skipped
          dry_run -> :dry_run
          true -> subscription_id |> Stripe.Subscription.cancel(%{invoice_now: false, prorate: false}) |> cleanup_result()
        end

      %{subscription_id: subscription_id, account_id: subscription.account_id, action: action, result: result}
    end)
  end

  defp air_subscription_cleanup_action(subscription_id) do
    free_price_ids = MapSet.union(air_price_ids(), configured_runner_price_ids())

    with {:ok, %{status: status} = stripe_subscription} when status in ["active", "trialing"] <-
           Stripe.Subscription.retrieve(subscription_id),
         [] <-
           stripe_subscription.items.data
           |> Enum.map(&subscription_item_price_id/1)
           |> Enum.reject(&MapSet.member?(free_price_ids, &1)),
         {:ok, nil} <- open_invoice(stripe_subscription.customer) do
      :cancel
    else
      {:ok, %Stripe.Subscription{status: status}} -> {:skip, {:status, status}}
      {:ok, _invoice} -> {:skip, :open_invoice}
      price_ids when is_list(price_ids) -> {:skip, {:unexpected_prices, price_ids}}
      {:error, error} -> {:skip, {:error, error}}
    end
  end

  defp cleanup_result({:ok, _cancelled}), do: :ok
  defp cleanup_result({:error, error}), do: {:error, error}

  defp air_price_ids do
    prices = (Tuist.Environment.stripe_prices() || %{})["air"] || %{}
    MapSet.new(List.wrap(prices["flat_monthly"]) ++ List.wrap(prices["usage"]))
  end

  # By customer rather than subscription: Stripe documents cancellation as
  # stopping the collection of every finalized invoice the customer has.
  defp open_invoice(customer_id) do
    case Stripe.Invoice.list(%{customer: customer_id, status: "open", limit: 1}) do
      {:ok, %{data: [invoice | _]}} -> {:ok, invoice}
      {:ok, %{data: []}} -> {:ok, nil}
      {:error, error} -> {:error, error}
    end
  end

  @doc """
  Moves live subscriptions off retired runner Prices onto the Price that
  replaced each one under `stripe.prices.runners`.

  The change is made in place, mid-period, which on these classic-mode
  subscriptions drops runner usage already reported on the item: Stripe
  bills only usage reported after it, and no longer adds usage reported
  during the finalization grace period of the invoice that closes the
  period. So a subscription is only changed here when it has no runner
  usage at stake, none in its current period and none in the last
  #{@runner_price_swap_lookback_days} days, which covers usage still being
  reported onto the invoice that closed its previous period. What a
  changed subscription can still lose is runner time on the final day of
  the current period, reported after the period has closed.

  A subscription with runner usage, or with a subscription schedule, is
  skipped and reported. It moves at its next renewal through a schedule
  phase instead, whose transition invoice does pick up grace-period usage.

  Dry run by default. Run it from a remote console:

      Tuist.Billing.migrate_retired_runner_prices()
      Tuist.Billing.migrate_retired_runner_prices(dry_run: false)

  Returns one entry per subscription still carrying a retired Price, with
  its `action` and its `result`.
  """
  def migrate_retired_runner_prices(opts \\ []) do
    dry_run = Keyword.get(opts, :dry_run, true)

    case runner_price_replacements() do
      replacements when map_size(replacements) == 0 -> []
      replacements -> migrate_retired_runner_prices(replacements, dry_run)
    end
  end

  defp migrate_retired_runner_prices(replacements, dry_run) do
    from(s in Subscription,
      where: s.status in ^@live_subscription_statuses,
      order_by: [asc: s.inserted_at]
    )
    |> Repo.all()
    |> Enum.flat_map(fn %Subscription{subscription_id: subscription_id} = subscription ->
      case runner_price_migration_action(subscription, replacements) do
        :up_to_date ->
          []

        action ->
          result =
            case action do
              {:swap, _items} when dry_run -> :dry_run
              {:swap, items} -> swap_runner_prices(subscription_id, items)
              _skip -> :skipped
            end

          [%{subscription_id: subscription_id, account_id: subscription.account_id, action: action, result: result}]
      end
    end)
  end

  defp runner_price_migration_action(%Subscription{subscription_id: subscription_id} = subscription, replacements) do
    case Stripe.Subscription.retrieve(subscription_id) do
      {:ok, stripe_subscription} ->
        retired =
          Enum.filter(stripe_subscription.items.data, &Map.has_key?(replacements, subscription_item_price_id(&1)))

        cond do
          retired == [] ->
            :up_to_date

          not is_nil(Map.get(stripe_subscription, :schedule)) ->
            {:skip, :scheduled}

          runner_usage_at_stake?(subscription.account_id, stripe_subscription) ->
            {:skip, :runner_usage}

          true ->
            {:swap, Enum.map(retired, &%{id: &1.id, price: Map.fetch!(replacements, subscription_item_price_id(&1))})}
        end

      {:error, error} ->
        {:skip, {:error, error}}
    end
  end

  defp runner_usage_at_stake?(account_id, stripe_subscription) do
    case Map.get(stripe_subscription, :current_period_start) do
      period_start when is_integer(period_start) ->
        now = DateTime.utc_now()
        lookback = DateTime.add(now, -@runner_price_swap_lookback_days, :day)
        since = Enum.min([DateTime.from_unix!(period_start), lookback], DateTime)

        RunnerBilling.compute_milliseconds(account_id, since, now) > 0 or
          RemoteExecutionUsage.compute_units(account_id, since, now) > 0 or
          SandboxPricing.metered_units(account_id, since, now) != %{}

      _ ->
        true
    end
  end

  defp swap_runner_prices(subscription_id, items) do
    subscription_id
    |> Stripe.Subscription.update(%{items: items, proration_behavior: "none"})
    |> cleanup_result()
  end

  @doc """
  Adds the runner items a live subscription is missing because their
  platform's Price went live after the subscription last picked runner
  items up.

  A new subscription, a plan change and the end of a runner trial all
  carry every configured runner Price, but nothing revisits a
  subscription that already has its runner items when another
  platform's Price is configured. Only subscriptions already billed for
  runners are changed: those carrying a runner item, current or retired.
  That leaves out every subscription carrying none on purpose, an
  account on a runner trial and plans whose terms do not bill runners.

  Items are added with `proration_behavior: "none"`, and a metered item
  only bills usage reported after it exists, so nothing the platform ran
  before is invoiced. A subscription with a subscription schedule is
  skipped and reported, since the schedule's next phase would replace
  its items.

  Dry run by default. Run it from a remote console:

      Tuist.Billing.add_missing_runner_items()
      Tuist.Billing.add_missing_runner_items(dry_run: false)

  Returns one entry per subscription missing a runner item, with its
  `action` and its `result`.
  """
  def add_missing_runner_items(opts \\ []) do
    dry_run = Keyword.get(opts, :dry_run, true)
    meters = runner_price_meters()
    configured = configured_runner_prices(Tuist.Environment.stripe_prices() || %{})

    from(s in Subscription,
      where: s.status in ^@live_subscription_statuses,
      order_by: [asc: s.inserted_at]
    )
    |> Repo.all()
    |> Enum.flat_map(fn %Subscription{subscription_id: subscription_id} = subscription ->
      case missing_runner_items_action(subscription_id, meters, configured) do
        :up_to_date ->
          []

        action ->
          result =
            case action do
              {:add, _items} when dry_run -> :dry_run
              {:add, items} -> add_runner_items(subscription_id, items)
              _skip -> :skipped
            end

          [%{subscription_id: subscription_id, account_id: subscription.account_id, action: action, result: result}]
      end
    end)
  end

  defp missing_runner_items_action(subscription_id, meters, configured) do
    case Stripe.Subscription.retrieve(subscription_id) do
      {:ok, stripe_subscription} ->
        present_meters =
          stripe_subscription.items.data
          |> Enum.map(&Map.get(meters, subscription_item_price_id(&1)))
          |> Enum.reject(&is_nil/1)
          |> MapSet.new()

        missing = Enum.reject(configured, &MapSet.member?(present_meters, Map.get(meters, &1.price)))

        cond do
          MapSet.size(present_meters) == 0 or missing == [] -> :up_to_date
          not is_nil(Map.get(stripe_subscription, :schedule)) -> {:skip, :scheduled}
          true -> {:add, missing}
        end

      {:error, error} ->
        {:skip, {:error, error}}
    end
  end

  defp add_runner_items(subscription_id, items) do
    subscription_id
    |> Stripe.Subscription.update(%{items: items, proration_behavior: "none"})
    |> cleanup_result()
  end

  # Each retired runner Price id mapped to the current Price for its meter.
  # A meter with no current Price has nothing to move its items to.
  defp runner_price_replacements do
    prices = Tuist.Environment.stripe_prices() || %{}
    current = Map.get(prices, "runners", %{})

    for {meter, price_ids} <- Map.get(prices, "retired_runners", %{}),
        replacement = Map.get(current, meter),
        is_binary(replacement) and replacement != "",
        price_id <- List.wrap(price_ids),
        into: %{},
        do: {price_id, replacement}
  end

  @doc """
  Handles a failed invoice charge reported by Stripe: tells the account's
  admins about the first failure of an automatically charged subscription
  invoice. See `Tuist.Billing.PaymentFailedNotifications`.
  """
  def on_invoice_payment_failed(invoice), do: PaymentFailedNotifications.enqueue(invoice)

  def on_subscription_change(subscription) do
    case Accounts.get_account_from_customer_id(subscription.customer) do
      {:error, :not_found} ->
        # We had a race-condition that caused multiple customers to be created on Stripe
        # for the same account. Because of that, we were getting webhooks for customers
        # that we couldn't look up in our database. Until we sync the customers, we'll
        # ignore the webhooks for those customers.
        :ok

      {:ok, account} ->
        if prepaid_instalment_subscription?(subscription),
          do: :ok,
          else: on_subscription_change_for_account(subscription, account)
    end
  end

  @doc """
  Whether `subscription` is a Stripe subscription that only charges the
  instalments of a prepaid runner pool (`Tuist.Ops.RunnerBilling`), marked
  with `tuist_runner_prepaid_instalments = "true"` metadata when it is
  created in Stripe.

  It sits beside the subscription the account keeps its plan through, has
  no plan Price, and is never stored: storing it would make it the account's
  current subscription, and its plan cannot be resolved.
  """
  def prepaid_instalment_subscription?(subscription) do
    metadata = Map.get(subscription, :metadata) || %{}
    Enum.any?(metadata, fn {key, value} -> to_string(key) == "tuist_runner_prepaid_instalments" and value == "true" end)
  end

  # An event about a subscription already stored as ended was sent before it
  # ended and arrived late or was redelivered. Applying it would give the
  # account back a plan with no subscription left to bill it.
  defp on_subscription_change_for_account(subscription, account) do
    case Repo.get_by(Subscription, subscription_id: subscription.id) do
      %Subscription{status: status} when status in @ended_subscription_statuses -> :ok
      current_subscription -> apply_subscription_change(subscription, account, current_subscription)
    end
  end

  defp apply_subscription_change(subscription, account, current_subscription) do
    plan = get_plan(subscription)

    trial_end = stripe_timestamp(subscription, :trial_end)
    current_period_start = stripe_timestamp(subscription, :current_period_start)
    current_period_end = stripe_timestamp(subscription, :current_period_end)

    stored =
      cond do
        plan == :none ->
          raise "Unable to determine plan from subscription items. Subscription ID: #{subscription.id}, Price IDs: #{inspect(Enum.map(subscription.items.data, & &1.price.id))}"

        is_nil(current_subscription) ->
          %Subscription{}
          |> Subscription.create_changeset(%{
            plan: plan,
            subscription_id: subscription.id,
            status: subscription.status,
            account_id: account.id,
            default_payment_method: subscription.default_payment_method,
            trial_end: trial_end,
            cancel_at_period_end: Map.get(subscription, :cancel_at_period_end, false) || false,
            current_period_start: current_period_start,
            current_period_end: current_period_end
          })
          |> Repo.insert!()

        true ->
          current_subscription
          |> Subscription.update_changeset(%{
            plan: plan,
            status: subscription.status,
            default_payment_method: subscription.default_payment_method,
            trial_end: trial_end,
            cancel_at_period_end: Map.get(subscription, :cancel_at_period_end, false) || false,
            current_period_start: current_period_start,
            current_period_end: current_period_end
          })
          |> Repo.update!()
      end

    # Air starts with lower runner and macOS sandbox limits than the paid
    # plans; a live paid subscription brings the account up to its plan's.
    # `plan` is `get_plan/1`'s string, the stored row's is the atom.
    if stored.status in @live_subscription_statuses do
      RunnerConcurrency.raise_to_plan_defaults(account, stored.plan)
      SandboxConcurrency.raise_to_plan_defaults(account, stored.plan)
    end

    notify_when_turned_unpaid(account, current_subscription, subscription)

    :ok
  end

  # Only the transition is news. The row read before the update carries the
  # previous status, so a redelivered event finds it already `unpaid`.
  defp notify_when_turned_unpaid(account, current_subscription, %{status: "unpaid"}) do
    if is_nil(current_subscription) or current_subscription.status != "unpaid" do
      PaymentFailedNotifications.enqueue_subscription_unpaid(account)
    end
  end

  defp notify_when_turned_unpaid(_account, _current_subscription, _subscription), do: nil

  # A payload that carries no such timestamp clears the column rather than
  # leaving the previous one in place: a stale period is read as the
  # current one, while an absent one falls back to asking Stripe.
  defp stripe_timestamp(subscription, key) do
    case Map.get(subscription, key) do
      timestamp when is_integer(timestamp) -> DateTime.from_unix!(timestamp)
      _ -> nil
    end
  end

  defp get_plan(subscription) do
    subscription_prices = Enum.map(subscription.items.data, & &1.price.id)
    available_prices = Tuist.Environment.stripe_prices()

    plan =
      available_prices
      |> Enum.filter(fn prices ->
        plan_prices?(prices) and plan_valid?(prices, subscription_prices)
      end)
      |> Enum.map(&elem(&1, 0))
      |> List.first()

    if plan == nil, do: :none, else: plan
  end

  defp plan_prices?({_plan, prices}) do
    is_map(prices) and Map.has_key?(prices, "flat_monthly")
  end

  defp plan_valid?({plan, plan_prices}, subscription_prices) do
    flat = List.wrap(plan_prices["flat_monthly"])

    if plan == "enterprise" do
      Enum.any?(flat, &Enum.member?(subscription_prices, &1))
    else
      usage = List.wrap(plan_prices["usage"])

      # The subscription must include the flat price, and either the plan's
      # own usage Prices or the Prices of the usage meters. Air and open
      # source subscriptions carry the plan's usage Prices, which charge
      # nothing, while Pro subscriptions carry the meters.
      (Enum.all?(usage, &Enum.member?(subscription_prices, &1)) or
         usage_meters_subscribed?(subscription_prices)) and
        Enum.any?(flat, &Enum.member?(subscription_prices, &1))
    end
  end

  # One of the meters' Prices is enough, so a subscription missing some of
  # them still resolves to its plan rather than raising at the next webhook.
  defp usage_meters_subscribed?(subscription_prices) do
    Enum.any?(usage_meter_price_ids(), &Enum.member?(subscription_prices, &1))
  end

  def get_customer_by_id(customer_id) do
    {:ok, customer} = Stripe.Customer.retrieve(customer_id)

    %Customer{
      id: customer.id,
      email: customer.email
    }
  end

  def get_payment_method_id_from_subscription_id(subscription_id) do
    with {:ok, %{default_payment_method: nil, customer: customer_id}} <-
           Stripe.Subscription.retrieve(subscription_id),
         {:ok, %{invoice_settings: %{default_payment_method: payment_method}}} <-
           Stripe.Customer.retrieve(customer_id) do
      payment_method
    else
      {:ok, %{default_payment_method: payment_method}} when not is_nil(payment_method) ->
        payment_method

      _ ->
        nil
    end
  end

  def get_payment_method_by_id(payment_method_id) do
    {:ok, payment_method} = Stripe.PaymentMethod.retrieve(payment_method_id)

    card =
      if is_nil(payment_method.card),
        do: nil,
        else: %Card{
          cardholder_name: payment_method.billing_details.name,
          brand: payment_method.card.brand,
          last4: payment_method.card.last4,
          exp_month: payment_method.card.exp_month,
          exp_year: payment_method.card.exp_year
        }

    %PaymentMethod{
      id: payment_method.id,
      type: payment_method.type,
      card: card
    }
  end

  @doc """
  The subscription statuses an account keeps its plan through: `active`,
  `trialing`, and `past_due` while Stripe retries a failed renewal.
  """
  def live_subscription_statuses, do: @live_subscription_statuses

  @doc """
  Given an account, it returns the latest subscription it keeps its plan
  through. See `live_subscription_statuses/0`.
  """
  def get_current_active_subscription(%Account{} = account) do
    Repo.one(
      from(s in Subscription,
        where: s.account_id == ^account.id,
        where: s.status in ^@live_subscription_statuses,
        order_by: [desc: s.inserted_at],
        limit: 1
      )
    )
  end

  @doc """
  Whether the account lost its paid plan because Stripe gave up collecting a
  subscription payment, and nothing has replaced that subscription since.

  Such an account resolves to Air like one that never subscribed, but what
  brings its plan back is paying the open invoice, not upgrading.
  """
  def payment_failed?(%Account{} = account) do
    MapSet.member?(payment_failed_account_ids([account.id]), account.id)
  end

  @doc """
  The ids among `account_ids` for which `payment_failed?/1` holds, in one query.
  """
  def payment_failed_account_ids([]), do: MapSet.new()

  def payment_failed_account_ids(account_ids) do
    live_account_ids =
      from(s in Subscription,
        where: s.account_id in ^account_ids and s.status in ^@live_subscription_statuses,
        select: s.account_id
      )

    from(s in Subscription,
      where: s.account_id in ^account_ids and s.status == "unpaid",
      where: s.account_id not in subquery(live_account_ids),
      distinct: true,
      select: s.account_id
    )
    |> Repo.all()
    |> MapSet.new()
  end

  @doc """
  Where the account settles what its subscription owes, or `nil` when it owes
  nothing: the latest subscription it keeps its plan through, or still owes
  on, is `past_due` or `unpaid`.

  Paying the open invoice is what returns that subscription to `active`, so
  this is the invoice's hosted page. Without an open invoice to pay, it is the
  billing portal, where the payment method is updated for the next attempt.
  """
  def outstanding_payment_url(%Account{} = account) do
    case outstanding_subscription(account) do
      %Subscription{} = subscription -> payment_settlement_url(account, subscription)
      nil -> nil
    end
  end

  defp outstanding_subscription(%Account{} = account) do
    from(s in Subscription,
      where: s.account_id == ^account.id,
      where: s.status in ^(@live_subscription_statuses ++ @outstanding_subscription_statuses),
      order_by: [desc: s.inserted_at, desc: s.id],
      limit: 1
    )
    |> Repo.one()
    |> case do
      %Subscription{status: status} = subscription when status in @outstanding_subscription_statuses -> subscription
      _ -> nil
    end
  end

  defp payment_settlement_url(%Account{} = account, %Subscription{subscription_id: subscription_id}) do
    case Stripe.Invoice.list(%{subscription: subscription_id, status: "open", limit: 1}) do
      {:ok, %{data: [%{hosted_invoice_url: url} | _]}} when is_binary(url) -> url
      _ -> create_session(account.customer_id).url
    end
  end

  @doc """
  Returns the effective plan for an account.

  Accounts without a live subscription use the Air plan. See
  `live_subscription_statuses/0`.
  """
  def effective_plan(%Account{subscriptions: subscriptions}) when is_list(subscriptions) do
    subscriptions
    |> Enum.filter(&(&1.status in @live_subscription_statuses))
    |> case do
      [] -> :air
      active -> active |> latest_subscription() |> Map.fetch!(:plan)
    end
  end

  def effective_plan(%Account{} = account) do
    case get_current_active_subscription(account) do
      %{plan: plan} when is_atom(plan) -> plan
      _ -> :air
    end
  end

  @doc """
  Whether the account has exhausted the free tier and must upgrade before it
  can reach the cache again.

  Only Air accounts are gated. An account whose paid subscription lapsed
  resolves to Air, so it is gated on the same terms as one that never
  subscribed. A subscription Stripe is still retrying a payment for has not
  lapsed, see `live_subscription_statuses/0`. The free tier is exhausted once
  either cache allowance is reached, see `over_free_tier?/1`.
  """
  def cache_access_blocked?(%Account{} = account) do
    effective_plan(account) == :air and over_free_tier?(account)
  end

  @doc """
  Starts `account`'s free tier over from now.

  The counters and the timestamp move together, and the timestamp is the one
  that is easy to miss. The counters are what `cache_access_blocked?/1`
  reads, so zeroing them is what unblocks the account. `free_tier_reset_at`
  is what makes that survive: the nightly refresh counts usage from
  `max(beginning_of_month, free_tier_reset_at)`, so a reset that left the
  timestamp behind would be recomputed straight back over the threshold at
  the next sweep.

  This grants a fresh allowance for the rest of the month, not an
  exemption. The reset goes inert on the first of the next month, when
  the counting window returns to the month boundary on its own.
  """
  def reset_free_tier(%Account{} = account) do
    account
    |> Account.free_tier_reset_changeset(%{
      free_tier_reset_at: DateTime.utc_now(),
      current_month_cache_egress_megabytes: 0,
      current_month_cache_requests: 0
    })
    |> Repo.update()
  end

  @doc """
  The ids of the given accounts whose free tier is exhausted.

  Only accounts already past their threshold need their plan resolved, and
  those are resolved in one query rather than one apiece, so the cache
  authorization paths do not scale a query per account the subject can reach.
  """
  def cache_blocked_account_ids(accounts) do
    candidates =
      accounts
      |> Enum.uniq_by(& &1.id)
      |> Enum.filter(&over_free_tier?/1)

    case candidates do
      [] ->
        MapSet.new()

      candidates ->
        plans = latest_active_plans(Enum.map(candidates, & &1.id))

        candidates
        |> Enum.filter(&(Map.get(plans, &1.id, :air) == :air))
        |> MapSet.new(& &1.id)
    end
  end

  # Ordered rather than compared in memory: `Enum.group_by/3` keeps the order it
  # is given within each group, and comparing `inserted_at` structs by term
  # order is not chronological.
  defp latest_active_plans(account_ids) do
    from(s in Subscription,
      where: s.account_id in ^account_ids,
      where: s.status in ^@live_subscription_statuses,
      order_by: [desc: s.inserted_at, desc: s.id],
      select: {s.account_id, s.plan}
    )
    |> Repo.all()
    |> Enum.group_by(fn {account_id, _plan} -> account_id end, fn {_account_id, plan} -> plan end)
    |> Map.new(fn {account_id, [latest | _]} -> {account_id, latest} end)
  end

  @doc """
  Whether the account's metered cache usage this month has reached either
  cache allowance, regardless of its plan.

  An account on a runner trial never has: the trial is extended to accounts
  we are bringing onto runners, typically before they subscribe, and it would
  defeat it to cut their cache off at Air's caps meanwhile. Every Air limit
  that reads this (`cache_access_blocked?/1`, `cache_blocked_account_ids/1`
  and the API's `BillingPlug`) therefore leaves a trial account alone.

  Both counters are refreshed nightly, so the check never reaches ClickHouse
  from the cache authorization path.
  """
  def over_free_tier?(%Account{} = account) do
    not Trials.on_trial?(account) and
      UsagePricing.cache_allowance_reached?(%{
        egress_megabytes: account.current_month_cache_egress_megabytes,
        requests: account.current_month_cache_requests
      })
  end

  defp latest_subscription([subscription | subscriptions]) do
    Enum.reduce(subscriptions, subscription, fn candidate, latest ->
      case NaiveDateTime.compare(candidate.inserted_at, latest.inserted_at) do
        :gt -> candidate
        :lt -> latest
        :eq -> if candidate.id > latest.id, do: candidate, else: latest
      end
    end)
  end

  @doc """
  Creates a new token usage record for billing purposes.
  """
  def create_token_usage(attrs) do
    %TokenUsage{}
    |> TokenUsage.changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Gets token usage statistics for a specific feature and resource.
  """
  def token_usage_for_resource(feature, resource_id) do
    query =
      from(tu in TokenUsage,
        where: tu.feature == ^feature and tu.feature_resource_id == ^resource_id,
        select: %{
          total_input_tokens: coalesce(sum(tu.input_tokens), 0),
          total_output_tokens: coalesce(sum(tu.output_tokens), 0),
          average_tokens:
            fragment(
              "CASE WHEN count(distinct ?) > 0 THEN (coalesce(sum(?), 0) + coalesce(sum(?), 0)) / count(distinct ?) ELSE 0 END",
              tu.feature_resource_id,
              tu.input_tokens,
              tu.output_tokens,
              tu.feature_resource_id
            ),
          total_tokens: coalesce(sum(tu.input_tokens), 0) + coalesce(sum(tu.output_tokens), 0)
        }
      )

    case Repo.one(query) do
      nil -> %{total_input_tokens: 0, total_output_tokens: 0, average_tokens: 0, total_tokens: 0}
      result -> result
    end
  end

  @doc """
  Gets token usage for all accounts for a specific feature, with 30-day and 12-month stats.
  """
  def feature_token_usage_by_account(feature) do
    thirty_days_ago = DateTime.add(DateTime.utc_now(), -30, :day)
    twelve_months_ago = DateTime.add(DateTime.utc_now(), -365, :day)

    query =
      from(tu in TokenUsage,
        join: a in assoc(tu, :account),
        where: tu.feature == ^feature and tu.timestamp >= ^twelve_months_ago,
        group_by: [tu.account_id, a.name],
        select: %{
          account_id: tu.account_id,
          account_name: a.name,
          twelve_month_total_input_tokens: coalesce(sum(tu.input_tokens), 0),
          twelve_month_total_output_tokens: coalesce(sum(tu.output_tokens), 0),
          twelve_month_total_tokens: coalesce(sum(tu.input_tokens), 0) + coalesce(sum(tu.output_tokens), 0),
          twelve_month_average_tokens:
            fragment(
              "CASE WHEN count(distinct ?) > 0 THEN (coalesce(sum(?), 0) + coalesce(sum(?), 0)) / count(distinct ?) ELSE 0 END",
              tu.feature_resource_id,
              tu.input_tokens,
              tu.output_tokens,
              tu.feature_resource_id
            ),
          thirty_day_total_input_tokens:
            coalesce(
              sum(
                fragment(
                  "CASE WHEN ? >= ? THEN ? ELSE 0 END",
                  tu.timestamp,
                  ^thirty_days_ago,
                  tu.input_tokens
                )
              ),
              0
            ),
          thirty_day_total_output_tokens:
            coalesce(
              sum(
                fragment(
                  "CASE WHEN ? >= ? THEN ? ELSE 0 END",
                  tu.timestamp,
                  ^thirty_days_ago,
                  tu.output_tokens
                )
              ),
              0
            ),
          thirty_day_total_tokens:
            coalesce(
              sum(
                fragment(
                  "CASE WHEN ? >= ? THEN ? ELSE 0 END",
                  tu.timestamp,
                  ^thirty_days_ago,
                  tu.input_tokens
                )
              ),
              0
            ) +
              coalesce(
                sum(
                  fragment(
                    "CASE WHEN ? >= ? THEN ? ELSE 0 END",
                    tu.timestamp,
                    ^thirty_days_ago,
                    tu.output_tokens
                  )
                ),
                0
              ),
          thirty_day_average_tokens:
            fragment(
              "CASE WHEN count(distinct CASE WHEN ? >= ? THEN ? END) > 0 THEN (coalesce(sum(CASE WHEN ? >= ? THEN ? ELSE 0 END), 0) + coalesce(sum(CASE WHEN ? >= ? THEN ? ELSE 0 END), 0)) / count(distinct CASE WHEN ? >= ? THEN ? END) ELSE 0 END",
              tu.timestamp,
              ^thirty_days_ago,
              tu.feature_resource_id,
              tu.timestamp,
              ^thirty_days_ago,
              tu.input_tokens,
              tu.timestamp,
              ^thirty_days_ago,
              tu.output_tokens,
              tu.timestamp,
              ^thirty_days_ago,
              tu.feature_resource_id
            )
        }
      )

    query
    |> Repo.all()
    |> Enum.map(fn result ->
      %{
        account_id: result.account_id,
        account_name: result.account_name,
        twelve_month: %{
          total_input_tokens: result.twelve_month_total_input_tokens,
          total_output_tokens: result.twelve_month_total_output_tokens,
          total_tokens: result.twelve_month_total_tokens,
          average_tokens: result.twelve_month_average_tokens
        },
        thirty_day: %{
          total_input_tokens: result.thirty_day_total_input_tokens,
          total_output_tokens: result.thirty_day_total_output_tokens,
          total_tokens: result.thirty_day_total_tokens,
          average_tokens: result.thirty_day_average_tokens
        }
      }
    end)
    |> Enum.sort_by(& &1.twelve_month.total_tokens, :desc)
  end

  @doc """
  Gets language-model token usage for a customer within the supplied
  half-open billing period. Returns `{input_tokens, output_tokens}`.
  """
  def customer_llm_token_usage(customer_id, %DateTime{} = period_start, %DateTime{} = period_end) do
    Repo.one(
      from(tu in TokenUsage,
        join: a in assoc(tu, :account),
        where:
          a.customer_id == ^customer_id and tu.timestamp >= ^period_start and
            tu.timestamp < ^period_end,
        select: {coalesce(sum(tu.input_tokens), 0), coalesce(sum(tu.output_tokens), 0)}
      )
    )
  end

  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  def humanize_payment_method_type(type) do
    case type do
      "acss_debit" -> "ACSS Debit"
      "affirm" -> "Affirm"
      "afterpay_clearpay" -> "Afterpay/Clearpay"
      "alipay" -> "Alipay"
      "au_becs_debit" -> "AU BECS Debit"
      "bacs_debit" -> "BACS Debit"
      "bancontact" -> "Bancontact"
      "blik" -> "BLIK"
      "boleto" -> "Boleto"
      "card" -> "Card"
      "card_present" -> "Card Present"
      "cashapp" -> "Cash App"
      "customer_balance" -> "Customer Balance"
      "eps" -> "EPS"
      "fpx" -> "FPX"
      "giropay" -> "Giropay"
      "grabpay" -> "GrabPay"
      "ideal" -> "iDEAL"
      "interac_present" -> "Interac Present"
      "klarna" -> "Klarna"
      "konbini" -> "Konbini"
      "link" -> "Link"
      "oxxo" -> "OXXO"
      "p24" -> "Przelewy24"
      "paynow" -> "PayNow"
      "paypal" -> "PayPal"
      "pix" -> "PIX"
      "promptpay" -> "PromptPay"
      "revolut_pay" -> "Revolut Pay"
      "sepa_debit" -> "SEPA Debit"
      "sofort" -> "Sofort"
      "us_bank_account" -> "US Bank Account"
      "wechat_pay" -> "WeChat Pay"
      "zip" -> "Zip"
      _ -> "Unknown"
    end
  end
end
