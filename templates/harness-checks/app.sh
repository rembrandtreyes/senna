#!/usr/bin/env bash
# Copy to .harness/checks/app.sh in a project to say how /qa starts the app. It runs from the project's folder,
# in a scratch copy: once for the code before a change, stopped again, and once for the code after it.
#   PORT                 a free port. An app that picks its own has to print its address (http://localhost:...)
#   HARNESS_QA_VERSION   before or after
# Prepare what the app needs, then start it in the foreground. Everything started here is stopped at the end.
# The project's .env files are not in the copy: settings go in .harness/app.env (NAME=value lines, ignored by git).
# Local or test services only: the steps click, send and save for real.
set -euo pipefail

# Start both runs from the same data, or what the first one saves is there for the second:
#   npx supabase db reset
#   npx prisma migrate reset --force
#   rm -f dev.db && npm run db:seed

# Then one of these:
#   exec npm run dev
#   npm run build && exec npm run start
#   exec pnpm --filter web dev
#   exec go run ./cmd/server -addr ":$PORT"
#   exec cargo run -- --port "$PORT"
#   exec uv run uvicorn app.main:app --port "$PORT"
#   exec python manage.py runserver "$PORT" --noreload
echo "say in .harness/checks/app.sh how this project's app starts" >&2; exit 1
