-- Flaky tests (failed, then passed on a retry) in upstream's own CI, per test ID, browser and OS,
-- from the database microsoft/playwright's "Update test results DB" workflow keeps (its last 2000
-- runs, about a month). A run here is a test's run in one job; `recent` is the last 7 days. Headed
-- jobs (Chromium rolls only) are counted with the others. An OS without flakes has a row if
-- another has some.
COPY (
  WITH attempts AS (
    SELECT regexp_extract(test_title, '(?:^|› )([A-Z]{2}-\d{3}) ', 1) AS id,
      split_part(project_name, '-', 1) AS browser,
      -- The other names (ubuntu, debian, linux, tracing, none for docker) are Linux jobs.
      CASE WHEN bot_name LIKE '%macos%' THEN 'macos' WHEN regexp_matches(bot_name, 'windows|server20') THEN 'windows'
        ELSE 'linux' END AS os, *
    FROM test_results
    WHERE regexp_matches(project_name, '^(chromium|firefox|webkit)-(page|library)$') AND status <> 'skipped'
      -- The database has fork PRs' runs too, whose errors an outsider can write.
      AND event = 'push' AND head_branch = 'main'
  ), runs AS (
    SELECT id, browser, os, run_id, bot_name AS bot, max(run_started_at) AS started,
      bool_or(status = expected_status) AND bool_or(status NOT IN (expected_status, 'interrupted')) AS flaky,
      any_value(left(error_message, 1000)) FILTER (status NOT IN (expected_status, 'interrupted')) AS error
    FROM attempts WHERE id <> ''
    GROUP BY id, browser, os, run_id, run_attempt, bot_name, project_name, test_title
  ), bounds AS (
    SELECT min(started) AS first, max(started) AS last, last - INTERVAL 7 DAY AS split FROM runs
  ), counts AS (
    SELECT id, browser, os, count(*) AS runs, count(*) FILTER (flaky) AS flaky,
      count(*) FILTER (started > split) AS recent_runs, count(*) FILTER (flaky AND started > split) AS recent_flaky,
      strftime(max(started) FILTER (flaky), '%Y-%m-%d') AS last, arg_max(run_id, started) FILTER (flaky) AS last_run,
      arg_max(bot, started) FILTER (flaky) AS bot, arg_max(error, started) FILTER (flaky) AS error
    FROM runs, bounds GROUP BY id, browser, os
  ), kept AS (
    SELECT * FROM counts QUALIFY sum(flaky) OVER (PARTITION BY id, browser) > 0
  )
  SELECT (SELECT strftime(first, '%Y-%m-%d') FROM bounds) AS "from", (SELECT strftime(last, '%Y-%m-%d') FROM bounds) AS "to",
    (SELECT list(kept ORDER BY id, browser, os) FROM kept) AS rows
) TO 'upstream.json' (FORMAT json);
