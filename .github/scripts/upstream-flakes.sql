-- Flaky tests (failed, then passed on a retry) in upstream's own CI, per test ID and browser, from
-- the database microsoft/playwright's "Update test results DB" workflow keeps (its last 2000 runs,
-- about a month). A run here is a test's run in one job.
COPY (
  WITH attempts AS (
    SELECT regexp_extract(test_title, '(?:^|› )([A-Z]{2}-\d{3}) ', 1) AS id,
      split_part(project_name, '-', 1) AS browser, *
    FROM test_results
    WHERE regexp_matches(project_name, '^(chromium|firefox|webkit)-(page|library)$') AND status <> 'skipped'
  ), runs AS (
    SELECT id, browser, run_id, max(run_started_at) AS started,
      bool_or(status = expected_status) AND bool_or(status NOT IN (expected_status, 'interrupted')) AS flaky,
      any_value(left(error_message, 1000)) FILTER (status NOT IN (expected_status, 'interrupted')) AS error,
      any_value(bot_name) AS bot
    FROM attempts WHERE id <> ''
    GROUP BY id, browser, run_id, run_attempt, bot_name, project_name, test_title
  )
  SELECT id, browser, count(*) AS runs, count(*) FILTER (flaky) AS flaky,
    strftime(min(started), '%Y-%m-%d') AS "from", strftime(max(started), '%Y-%m-%d') AS "to",
    arg_max(run_id, started) FILTER (flaky) AS last_run,
    list({bot: bot, error: error} ORDER BY started DESC) FILTER (flaky)[:5] AS sightings
  FROM runs GROUP BY id, browser HAVING count(*) FILTER (flaky) > 0
) TO 'upstream.json' (FORMAT json, ARRAY true);
