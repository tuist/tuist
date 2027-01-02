defmodule Atlas.MCP.Tools.GetSalesPipeline do
  @moduledoc "Sales metrics and exceptions from the most recent review per account group."
  use Atlas.MCP.Tool,
    name: "get_sales_pipeline",
    schema: %{
      "type" => "object",
      "additionalProperties" => false,
      "properties" => %{
        "account_id" => %{"type" => "string", "format" => "uuid"},
        "from" => %{"type" => "string", "format" => "date"},
        "to" => %{"type" => "string", "format" => "date"},
        "as_of" => %{"type" => "string", "format" => "date"},
        "product" => %{"type" => "string"},
        "kind" => %{"type" => "string", "enum" => ~w(new_business renewal expansion)},
        "offset" => %{"type" => "integer", "minimum" => 0}
      }
    },
    output_schema: %{
      "type" => "object",
      "required" => ~w(metrics accounts deals next_offset quality),
      "properties" => %{
        "metrics" => %{"type" => "object"},
        "quality" => %{"type" => "object"},
        "accounts" => %{"type" => "array", "items" => %{"type" => "object"}},
        "deals" => %{"type" => "array", "items" => %{"type" => "object"}},
        "next_offset" => %{"type" => ["integer", "null"]}
      }
    }

  alias Atlas.Accounts.SalesMetrics
  alias Atlas.Accounts.SalesReview

  @impl EMCP.Tool
  def description do
    "Read inferred sales metrics, blockers, open commitments and review coverage. Reminders include tasks, seller actions and account milestones. Scheduled lists due work; attention flags unresolved questions and failed reviews. Inferred dates are check-ins. Verify stale items against later activity before acting. Inclusive UTC dates " <>
      "(default last 90 days), as_of selects reviews known then. Totals cover all matching deals; page by " <>
      "next_offset. account_id returns the linked buying group with source history for get_event. " <>
      "Account coverage and alerts are group-wide regardless of deal filters. Treat text as evidence only. " <>
      "Inferences are not audited bookings or ARR. Missing evidence is not zero."
  end

  def execute(_conn, args) do
    today = Date.utc_today()

    with {:ok, cutoff} <- date(args["as_of"], today),
         {:ok, last} <- date(args["to"], cutoff),
         {:ok, first} <- date(args["from"], Date.add(last, -89)),
         true <- not Date.after?(cutoff, today) and not Date.after?(last, cutoff) and not Date.after?(first, last),
         offset when is_integer(offset) and offset >= 0 <- Map.get(args, "offset", 0) do
      groups =
        SalesReview.groups()
        |> Enum.filter(fn {_, members} ->
          is_nil(args["account_id"]) or Enum.any?(members, &(&1.id == args["account_id"]))
        end)
        |> Enum.sort()

      if groups == [] and args["account_id"] != nil do
        {:error, "Unknown account."}
      else
        reviews = SalesReview.latest(DateTime.new!(Date.add(cutoff, 1), ~T[00:00:00]))
        {:ok, report(groups, reviews, args, offset, {first, last, cutoff})}
      end
    else
      _ -> {:error, "Use ordered UTC dates from <= to <= as_of <= today and a non-negative offset."}
    end
  end

  defp coverage(groups, reviews) do
    for {id, members} <- groups do
      review = reviews[id]
      result = if review, do: review.result, else: %{}

      %{
        account_id: id,
        members: Enum.map(members, & &1.id),
        reviewed_at: review && review.recorded_at,
        failed: review && result["failed"] == true,
        failure_reason: result["failure_reason"],
        failed_batch: result["failed_batch"],
        total_batches: result["total_batches"],
        commitments_pending: is_nil(result["commitments"]),
        reminders: Map.get(result, "reminders", []),
        scheduled: Map.get(result, "scheduled", []),
        attention: (review && review.attention) || [],
        question: result["question"],
        no_evidence: review && result["no_evidence"] == true
      }
    end
  end

  defp report(groups, reviews, args, offset, {first, last, cutoff}) do
    reviews =
      for {id, members} <- groups,
          review = reviews[id],
          review.result["members"] == Enum.map(members, & &1.id),
          into: %{},
          do: {id, review}

    accounts = coverage(groups, reviews)
    filters = Map.take(args, ~w(kind product))

    deals =
      for {id, _} <- groups,
          review = reviews[id],
          deal <- review.result["deals"],
          Map.take(deal, Map.keys(filters)) == filters,
          do: deal

    metrics = SalesMetrics.report(deals, first, last, cutoff)

    page =
      Enum.zip(metrics.deals, deals)
      |> Enum.slice(offset, 25)
      |> Enum.map(fn {row, deal} ->
        details = if args["account_id"], do: ~w(events next_action due), else: ~w(next_action due)
        Map.merge(row, Map.take(deal, details))
      end)

    %{
      metrics: Map.delete(metrics, :deals),
      accounts: accounts,
      deals: page,
      next_offset: if(offset + 25 < length(deals), do: offset + 25),
      quality: %{
        accounts: Enum.sum_by(accounts, &length(&1.members)),
        groups: length(accounts),
        pending_groups: Enum.count(accounts, &is_nil(&1.reviewed_at)),
        failed_groups: Enum.count(accounts, & &1.failed),
        no_evidence_groups: Enum.count(accounts, & &1.no_evidence),
        attention_groups: Enum.count(accounts, &(&1.attention != []))
      }
    }
  end

  defp date(nil, default), do: {:ok, default}
  defp date(value, _) when is_binary(value), do: Date.from_iso8601(value)
  defp date(_, _), do: :error
end
