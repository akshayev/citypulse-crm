#!/usr/bin/env bash
# Two backends claim due schedules at the same moment: only one may get a row.
# Needs the PG* variables from scripts/run_sql_tests.sh. Commits, then cleans up.
set -euo pipefail
q() { psql -X -At -q -v ON_ERROR_STOP=1 "$@"; }
cleanup() { q -c "DELETE FROM scrape_schedules WHERE city = 'Race town'" >/dev/null; }
trap cleanup EXIT
cleanup
q -c "INSERT INTO scrape_schedules (city, niche, days, run_at) VALUES ('Race town', 'gyms', '{1}', '10:00')" >/dev/null
q -c "UPDATE scrape_schedules SET next_run_at = now() - interval '1 minute' WHERE city = 'Race town'" >/dev/null

first=$(mktemp)
q >"$first" <<'SQL' &
BEGIN;
SET LOCAL ROLE service_role;
SELECT 'claimed:' || count(*) FROM claim_due_schedules() WHERE city = 'Race town';
SELECT pg_sleep(3);
COMMIT;
SQL
holder=$!
sleep 1
second=$(q <<'SQL'
BEGIN;
SET LOCAL ROLE service_role;
SELECT 'claimed:' || count(*) FROM claim_due_schedules() WHERE city = 'Race town';
COMMIT;
SQL
)
wait "$holder"
a=$(grep -o 'claimed:[0-9]*' "$first" || true)
rm -f "$first"
if [[ "$a" == "claimed:1" && "$second" == *"claimed:0"* ]]; then
  echo "ok    two sessions: only one claims the schedule"
else
  echo "FAIL  two sessions claimed '$a' and '$second'"
  exit 1
fi
