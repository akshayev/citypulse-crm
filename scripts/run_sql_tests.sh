#!/usr/bin/env bash
# Runs the database security tests in supabase/tests/ against a LOCAL Postgres
# (Supabase CLI stack by default). Each suite empties the app tables and loads its
# own fixtures inside a transaction that is rolled back.
#
#   scripts/run_sql_tests.sh              # all suites
#   scripts/run_sql_tests.sh 06           # suites whose file name contains "06"
#
# Connection: PGHOST/PGPORT/PGUSER/PGPASSWORD/PGDATABASE (defaults suit the
# Supabase local stack).
set -euo pipefail
cd "$(dirname "$0")/.."

export PGHOST="${PGHOST:-127.0.0.1}" PGPORT="${PGPORT:-54322}"
export PGUSER="${PGUSER:-postgres}" PGDATABASE="${PGDATABASE:-postgres}"
export PGPASSWORD="${PGPASSWORD:-postgres}"
export PGOPTIONS="${PGOPTIONS:-} -c client_min_messages=notice"

case "$PGHOST" in
  127.0.0.1 | localhost | ::1) ;;
  *)
    echo "Refusing to run against $PGHOST: these tests empty tables and are only for a local database." >&2
    exit 1
    ;;
esac

filter="${1:-}"
failed=0
total=0
for suite in supabase/tests/[0-9]*.sql; do
  [[ "$suite" == *"$filter"* ]] || continue
  if grep -qiE '^[[:space:]]*commit\b' "$suite"; then
    echo "$suite contains COMMIT; suites must stay inside the rolled-back transaction." >&2
    exit 1
  fi
  status=0
  output=$({ echo 'BEGIN;'; cat supabase/tests/_fixtures.sql "$suite"; echo; echo 'ROLLBACK;'; } |
    psql -X -q -v ON_ERROR_STOP=1 -o /dev/null 2>&1) || status=$?
  checks=$(grep -c 'NOTICE:  ok:' <<<"$output" || true)
  total=$((total + checks))
  if [[ $status -ne 0 || $checks -eq 0 ]]; then
    failed=1
    echo "FAIL  $suite (after $checks checks)"
    grep -v 'NOTICE:  ok:' <<<"$output" | tail -n 15
  else
    echo "ok    $suite ($checks checks)"
  fi
done

# Two sessions at once: this one has to commit, and cleans up after itself.
if [[ -z "$filter" || "race" == *"$filter"* ]]; then
  if supabase/tests/race_schedules.sh; then total=$((total + 1)); else failed=1; fi
fi

echo "$total checks"
exit "$failed"
