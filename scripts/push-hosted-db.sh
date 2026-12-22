#!/usr/bin/env bash
# Load supabase/migrations into the hosted portal database, and nothing else.
# Uses a connection string, so the Supabase CLI's own sign-in is neither used nor changed.
# The password is typed at a hidden prompt and is never saved. Seed data is not loaded.
set -euo pipefail
cd "$(dirname "$0")/.."
REF="kmshiljyxymfntztuswd"

echo "In Supabase: Connect > Session pooler. Copy the string without filling in the password."
printf 'Session pooler connection string: '
IFS= read -r url
if [[ "$url" == *"@db."*".supabase.co"* ]]; then
  echo "Stopped: that is the Direct connection string, which needs IPv6. Choose Session pooler instead." >&2; exit 1
fi
if [[ "$url" != "postgresql://postgres.$REF:"* || "$url" != *".pooler.supabase.com:5432/postgres" ]]; then
  echo "Stopped: this is not the session pooler string for project $REF." >&2; exit 1
fi
if [[ ! "$url" =~ ^postgresql://postgres\.$REF:\[[A-Z-]+\]@[a-z0-9.-]+:5432/postgres$ ]]; then
  echo "Stopped: leave the [YOUR-PASSWORD] placeholder in the string. The password is asked for next." >&2; exit 1
fi

printf 'Database password (hidden): '
IFS= read -rs password; echo
[[ -n "$password" ]] || { echo "Stopped: no password entered." >&2; exit 1; }
encoded="$(PW="$password" node -p 'encodeURIComponent(process.env.PW)')"

# Lists the migrations and asks before applying them.
npx --no-install supabase db push --db-url "postgresql://postgres.$REF:$encoded@${url#*@}"
