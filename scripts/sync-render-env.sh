#!/usr/bin/env bash
# Update the backend's environment variables on Render from backend/.env, one key at a
# time (other variables on the service are left untouched), then optionally deploy.
# Run it yourself: secrets go only from your machine to Render.
#
#   RENDER_SERVICE_ID=srv-xxxx scripts/sync-render-env.sh                 # dry run (names only)
#   RENDER_API_KEY=rnd_xxx RENDER_SERVICE_ID=srv-xxxx scripts/sync-render-env.sh --apply --deploy
#
# RENDER_API_KEY: Render dashboard -> Account Settings -> API Keys. Optional: if unset, the
# session key saved by `render login` (~/.render/cli.yaml) is used.
# RENDER_SERVICE_ID: `render services` (after `render login`) or the srv-... id in the service URL.
# CORS_ORIGINS defaults to the Vercel site; override with CORS_ORIGINS=... if needed.
set -euo pipefail
cd "$(dirname "$0")/../backend"

ENV_FILE=.env
FROM_FILE=(SUPABASE_URL SUPABASE_SERVICE_ROLE_KEY SERPAPI_KEY GEMINI_API_KEY GROQ_API_KEY
           GROQ_MODEL BACKEND_API_KEY MAX_GEMINI_CALLS_PER_DAY MAX_SCRAPER_RUNS_PER_DAY)
APPLY=0; DEPLOY=0; FAILED=0
for a in "$@"; do case "$a" in --apply) APPLY=1;; --deploy) DEPLOY=1;; *) echo "unknown flag $a"; exit 2;; esac; done
: "${RENDER_SERVICE_ID:?set RENDER_SERVICE_ID=srv-...}"
# No API key? Reuse the session key the Render CLI stored when you ran `render login`.
if [[ $APPLY -eq 1 && -z "${RENDER_API_KEY:-}" && -f "$HOME/.render/cli.yaml" ]]; then
  RENDER_API_KEY=$(awk '/^api:/{f=1;next} f&&/^ +key:/{print $2;exit}' "$HOME/.render/cli.yaml" | tr -d '"')
fi
if [[ $APPLY -eq 1 ]]; then
  : "${RENDER_API_KEY:?set RENDER_API_KEY=rnd_... or run render login}"
  pre=$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $RENDER_API_KEY" \
    "https://api.render.com/v1/services/$RENDER_SERVICE_ID")
  [[ "$pre" == 200 ]] || { echo "ERROR: Render rejected the key/service id (HTTP $pre). Run 'render login' again, or check RENDER_SERVICE_ID." >&2; exit 1; }
fi

get() { grep -E "^$1=" "$ENV_FILE" | head -1 | cut -d= -f2- | sed -e 's/^"//' -e 's/"$//'; }
declare -A V
for k in "${FROM_FILE[@]}"; do V[$k]="$(get "$k")"; done
V[APP_ENV]=production
V[CORS_ORIGINS]="${CORS_ORIGINS:-https://citypulse-crm.vercel.app}"
NAMES=("${FROM_FILE[@]}" APP_ENV CORS_ORIGINS)

[[ "${V[SUPABASE_URL]}" != *ibayxzyxkybxjlpvgiwj* ]] || { echo "ERROR: $ENV_FILE still points to the old Supabase project." >&2; exit 1; }
k="${V[BACKEND_API_KEY]}"
if [[ ${#k} -lt 24 || "$k" == "dev-secret-key-123" || "$k" == "changeme" ]]; then
  echo "ERROR: BACKEND_API_KEY in $ENV_FILE is weak/default; production would refuse to start." >&2; exit 1
fi

for n in "${NAMES[@]}"; do
  if [[ -z "${V[$n]}" ]]; then echo "  skip   $n (empty)"; continue; fi
  if [[ $APPLY -eq 0 ]]; then echo "  would set $n"; continue; fi
  body=$(python3 -c 'import json,sys; print(json.dumps({"value": sys.argv[1]}))' "${V[$n]}")
  code=$(curl -s -o /dev/null -w '%{http_code}' -X PUT \
    -H "Authorization: Bearer $RENDER_API_KEY" -H "Content-Type: application/json" \
    -d "$body" "https://api.render.com/v1/services/$RENDER_SERVICE_ID/env-vars/$n")
  if [[ "$code" == 200 || "$code" == 201 ]]; then echo "  set    $n"; else echo "  FAILED $n (HTTP $code)" >&2; FAILED=1; fi
done

if [[ $FAILED -eq 1 ]]; then echo "Some variables failed; not deploying." >&2; exit 1; fi
if [[ $APPLY -eq 1 && $DEPLOY -eq 1 ]]; then
  code=$(curl -s -o /dev/null -w '%{http_code}' -X POST -H "Authorization: Bearer $RENDER_API_KEY" \
    -H "Content-Type: application/json" -d '{}' "https://api.render.com/v1/services/$RENDER_SERVICE_ID/deploys")
  echo "Deploy requested (HTTP $code). Watch it with: render deploys list $RENDER_SERVICE_ID"
elif [[ $APPLY -eq 1 ]]; then echo "Done. Redeploy the service for the new values to take effect."
else echo "Dry run only. Re-run with --apply (and --deploy)."; fi
