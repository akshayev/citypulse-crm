#!/usr/bin/env bash
# Copy the frontend env vars from frontend/.env.local to the linked Vercel project
# (Production), then optionally redeploy. Run it yourself: values never leave your machine
# except to Vercel.
#
#   scripts/sync-vercel-env.sh              # dry run: lists variable NAMES only
#   scripts/sync-vercel-env.sh --apply      # push to Vercel (needs `vercel login` + `vercel link`)
#   scripts/sync-vercel-env.sh --apply --deploy
#
# BACKEND_URL is not read from .env.local (it points to localhost there). Export the
# deployed backend URL first:  BACKEND_URL=https://your-backend.onrender.com scripts/sync-vercel-env.sh --apply
set -euo pipefail
cd "$(dirname "$0")/../frontend"

ENV_FILE=.env.local
VARS=(NEXT_PUBLIC_SUPABASE_URL NEXT_PUBLIC_SUPABASE_ANON_KEY NEXT_PUBLIC_SUPABASE_PROXY
      BACKEND_API_KEY GEMINI_API_KEY GOOGLE_GENERATIVE_AI_API_KEY GEMINI_MODEL
      GROQ_API_KEY GROQ_MODEL NEXT_PUBLIC_GEMINI_DAILY_LIMIT)
APPLY=0; DEPLOY=0
for a in "$@"; do case "$a" in --apply) APPLY=1;; --deploy) DEPLOY=1;; *) echo "unknown flag $a"; exit 2;; esac; done

get() { grep -E "^$1=" "$ENV_FILE" | head -1 | cut -d= -f2- | sed -e 's/^"//' -e 's/"$//'; }

declare -A VALUES
for v in "${VARS[@]}"; do VALUES[$v]="$(get "$v")"; done
VALUES[BACKEND_URL]="${BACKEND_URL:-}"
NAMES=("${VARS[@]}" BACKEND_URL)

if [[ "${VALUES[NEXT_PUBLIC_SUPABASE_URL]}" == *ibayxzyxkybxjlpvgiwj* ]]; then
  echo "ERROR: $ENV_FILE still points to the old (deleted) Supabase project." >&2; exit 1
fi
[[ -n "${VALUES[BACKEND_URL]}" && "${VALUES[BACKEND_URL]}" != http*localhost* ]] || \
  echo "WARNING: BACKEND_URL not set to a deployed URL; it will be skipped." >&2

for n in "${NAMES[@]}"; do
  if [[ -z "${VALUES[$n]}" ]]; then echo "  skip   $n (empty)"; continue; fi
  if [[ $APPLY -eq 0 ]]; then echo "  would set $n"; continue; fi
  printf '%s' "${VALUES[$n]}" | vercel env add "$n" production --force >/dev/null
  echo "  set    $n"
done

if [[ $APPLY -eq 1 && $DEPLOY -eq 1 ]]; then
  echo "Deploying to production…"; vercel deploy --prod
elif [[ $APPLY -eq 1 ]]; then
  echo "Done. NEXT_PUBLIC_* values are baked in at build time: redeploy from the Vercel dashboard (or re-run with --deploy)."
else
  echo "Dry run only. Re-run with --apply (and --deploy) to push."
fi
