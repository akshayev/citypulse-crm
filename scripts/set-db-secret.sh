#!/usr/bin/env bash
# Store the Supabase Session-pooler URL as the GitHub Actions secret SUPABASE_DB_URL
# (used by keepalive.yml and backup.yml). Run it yourself; nothing is echoed or logged.
#   scripts/set-db-secret.sh
# You will be asked for (1) the Session pooler string copied from Supabase -> Connect
# (keep the [YOUR-...PASSWORD] placeholder in it) and (2) your database password.
set -euo pipefail
read -rsp "Session pooler string from Supabase (paste, Enter): " TPL; echo
read -rsp "Database password (type, Enter): " PW; echo
export TPL PW
URL=$(python3 - <<'PY'
import os, re, sys, urllib.parse as u
tpl, pw = os.environ["TPL"].strip(), os.environ["PW"]
if not tpl.startswith(("postgresql://", "postgres://")):
    sys.exit("ERROR: that is not a postgresql:// connection string.")
if not pw:
    sys.exit("ERROR: the password is empty.")
out, n = re.subn(r"\[[^\]]*PASSWORD[^\]]*\]", lambda _: u.quote(pw, safe=""), tpl, flags=re.I)
if n != 1:
    sys.exit("ERROR: could not find the [YOUR-...PASSWORD] placeholder in the string.")
print(out)
PY
)
printf %s "$URL" | gh secret set SUPABASE_DB_URL
unset TPL PW URL
echo "Done. Verify with: gh workflow run keepalive.yml"
