-- Read-only Pulse diagnostic, not a gateway classifier or alert filter.
-- For replay replace every now() with the same UTC timestamp.
WITH reports AS (
  SELECT timestamp,
    (regexp_match(body, '(?:^| )session_id="?([^" ]+)'))[1] AS sid,
    (regexp_match(body, '(?:^| )browser_name="?([^" ]+)'))[1] AS family,
    (regexp_match(body, '(?:^| )browser_language="?([^" ]+)'))[1] AS lang,
    (regexp_match(body, '(?:^| )page_url="?([^" ?#]+)'))[1] AS page,
    (regexp_match(body, '(?:^| )event_name="?([^" ]+)'))[1] AS ev,
    (regexp_match(body, '(?:^| )kind="?([^" ]+)'))[1] AS kind,
    (regexp_match(body, '(?:^| )context_rum_authentication="?([^" ]+)'))[1] AS auth,
    (regexp_match(body, '(?:^| )context_rum_surface="?([^" ]+)'))[1] AS surface,
    body
  FROM tuist_web_logs
  WHERE timestamp >= now() - INTERVAL '24 hours 20 minutes'
    AND timestamp < now()
    AND (regexp_match(body, '(?:^| )app_environment="?([^" ]+)'))[1] = 'prod'
    AND (body LIKE '%kind=measurement%' OR body LIKE '%event_name=session_start%'
         OR body LIKE '%event_name=faro.performance.navigation%')
), sessions AS (
  SELECT sid, min(timestamp) FILTER (WHERE kind = 'event' AND ev = 'session_start') AS started,
    min(family) AS family, min(lang) AS lang,
    max(CASE WHEN kind = 'event' AND ev = 'faro.performance.navigation'
                  AND (regexp_match(body, '(?:^| )event_data_responseStatus="?([^" ]+)'))[1] = '200'
             THEN 1 ELSE 0 END) AS nav,
    max(CASE WHEN body LIKE '% inp=%' THEN 1 ELSE 0 END) AS interacted,
    CASE WHEN count(DISTINCT page) > 1 THEN 1 ELSE 0 END AS continued,
    max(CASE WHEN kind = 'measurement' AND surface = 'marketing'
                  AND CAST((regexp_match(body, ' lcp="?([0-9]+[.]?[0-9]*)'))[1] AS DOUBLE PRECISION) > 4000
             THEN 1 ELSE 0 END) AS slow
  FROM reports
  WHERE length(sid) BETWEEN 1 AND 256 AND trim(sid) NOT IN ('', 'unknown')
  GROUP BY sid
  HAVING count(DISTINCT family) = 1 AND count(DISTINCT lang) = 1
    AND count(DISTINCT page) > 0
    AND count(*) FILTER (WHERE kind = 'measurement' AND surface = 'marketing' AND auth = 'anonymous') > 0
    AND count(*) FILTER (WHERE kind = 'measurement' AND auth = 'authenticated') = 0
), windows AS (
  SELECT started, family, lang, count(*) OVER w AS starts, sum(nav) OVER w AS navigations,
    sum(interacted) OVER w AS interactions, sum(continued) OVER w AS continuations,
    sum(slow) OVER w AS slow_loads
  FROM sessions
  WHERE started IS NOT NULL AND family <> 'unknown' AND lang <> 'unknown'
  WINDOW w AS (PARTITION BY family, lang ORDER BY started
               RANGE BETWEEN INTERVAL '5 minutes' PRECEDING AND CURRENT ROW)
)
SELECT DISTINCT started, family, lang, starts, navigations, interactions, continuations, slow_loads
FROM windows
WHERE started >= now() - INTERVAL '24 hours 15 minutes' AND started < now() - INTERVAL '15 minutes'
  AND starts >= 40 AND navigations * 2 >= starts AND interactions = 0 AND continuations = 0
ORDER BY starts DESC, started
