#!/bin/bash
# LOCAL ONLY: import the full client dump into the local MariaDB.
# The dump creates and selects the monal_trading database itself and already
# contains the `session` and `logins` tables. Unlike a --force import, any SQL
# error stops the import and the container, so a broken dump is noticed.
# After fixing the dump: docker compose down -v && docker compose up -d
# (The entrypoint may source this file, so it does not use `exit` on success.)
DUMP=/dump/updated-db.sql
if [ ! -s "$DUMP" ]; then
  echo "[db-init] ERROR: $DUMP is missing or empty (see DEPLOYMENT.md)" >&2
  exit 1
fi
echo "[db-init] importing $DUMP"
if ! mariadb -uroot ${MARIADB_ROOT_PASSWORD:+-p"$MARIADB_ROOT_PASSWORD"} < "$DUMP"; then
  echo "[db-init] ERROR: import failed" >&2
  exit 1
fi
echo "[db-init] import OK"
