defmodule Tuist.Ops.BillingReview do
  @moduledoc """
  Read-only signals for manual billing verification. Grouping keys stay in Postgres.
  Report the whole cohort when it reaches the threshold, then only new members.
  """

  alias Tuist.Repo

  def alerts(start_at, end_at, limit) do
    # Only the OIDC-verified Amp creator is evidence. Sandbox updates (including
    # ordinary lifecycle changes) must not renew an existing account's link.
    sql = """
    WITH fresh AS (
      SELECT id, created_at FROM accounts
      WHERE created_at >= $1::timestamptz - interval '72 hours' AND created_at < $2::timestamptz
    ), events AS (
      SELECT t.account_id, t.inserted_at, 'token' AS reason, 3 AS minimum,
             jsonb_build_array(lower(split_part(u.email, '@', 2)), t.name,
               ARRAY(SELECT DISTINCT scope FROM unnest(t.scopes) scope ORDER BY scope)) AS pattern
      FROM users u JOIN accounts a ON a.user_id = u.id JOIN account_tokens t ON t.account_id = a.id
      WHERE u.created_at >= $1 - interval '72 hours' AND u.created_at < $2
        AND t.inserted_at >= u.created_at AND t.inserted_at < u.created_at + interval '5 minutes'
        AND t.inserted_at < $2 AND split_part(u.email, '@', 2) <> '' AND btrim(t.name) <> ''
        AND (t.scopes && ARRAY['account:sandboxes:write','account:runners:write','account:remote_builds:write']
             OR (SELECT count(DISTINCT scope) FROM unnest(t.scopes) scope WHERE scope LIKE '%:write') >= 3)
      UNION ALL
      SELECT s.account_id, coalesce(s.amp_creator_verified_at, s.inserted_at), 'amp', 2, to_jsonb(s.amp_creator_user_id)
      FROM fresh a JOIN sandboxes s ON s.account_id = a.id
      WHERE btrim(s.amp_creator_user_id) <> '' AND s.inserted_at >= a.created_at
        AND coalesce(s.amp_creator_verified_at, s.inserted_at) < $2
        AND s.inserted_at < a.created_at + interval '72 hours'
      UNION ALL
      SELECT n.account_id, n.inserted_at, 'air', 1, jsonb_build_array(n.account_id, n.metric)
      FROM fresh a JOIN air_usage_notifications n ON n.account_id = a.id
      WHERE n.threshold = 100 AND n.metric <> 'remote_cache_hits'
        AND n.inserted_at >= a.created_at AND n.inserted_at < $2
        AND n.inserted_at < a.created_at + interval '72 hours'
    ), members AS (
      SELECT account_id, reason, minimum, pattern, min(inserted_at) AS first_seen
      FROM events GROUP BY account_id, reason, minimum, pattern
    ), cohorts AS (
      SELECT *, count(*) OVER cohort AS total,
             count(*) FILTER (WHERE first_seen < $1) OVER cohort AS previous
      FROM members WINDOW cohort AS (PARTITION BY reason, pattern)
    )
    SELECT c.account_id, array_agg(DISTINCT c.reason ORDER BY c.reason),
           e.risk_level IN ('elevated', 'highest') AND e.score IS NOT NULL AND e.refusal IS NULL AS escalated,
           count(*) OVER () AS alert_count
    FROM cohorts c JOIN accounts a ON a.id = c.account_id
    LEFT JOIN signup_evaluations e ON e.user_id = a.user_id
    WHERE c.total >= c.minimum AND (c.previous < c.minimum OR c.first_seen >= $1)
    GROUP BY c.account_id, e.risk_level, e.score, e.refusal
    ORDER BY escalated DESC NULLS LAST, c.account_id LIMIT $3
    """

    Repo.query!(sql, [start_at, end_at, limit]).rows
  end
end
