#!/bin/bash
set -Eeuo pipefail

if [[ $# -ne 2 ]]; then
  echo "Usage: sudo $0 <existing-bucket> <postgres/basebackup/YYYYMMDDTHHMMSSZ/>" >&2
  exit 2
fi
BUCKET=$1
PREFIX=${2#/}
PREFIX=${PREFIX%/}/
[[ "$PREFIX" == postgres/basebackup/* ]] || { echo 'Prefix must be below postgres/basebackup/' >&2; exit 2; }
command -v aws >/dev/null
RESTORE_ROOT=$(mktemp -d /var/lib/pgsql/restore-test.XXXXXX)
chown postgres:postgres "$RESTORE_ROOT"
PG_CTL=$(command -v pg_ctl)
PSQL=$(command -v psql)
cleanup() {
  sudo -u postgres "$PG_CTL" -D "$RESTORE_ROOT/data" -m fast stop >/dev/null 2>&1 || true
  rm -rf "$RESTORE_ROOT"
}
trap cleanup EXIT
mkdir "$RESTORE_ROOT/data"
chown postgres:postgres "$RESTORE_ROOT/data"
START_EPOCH=$(date +%s)
aws s3 sync "s3://${BUCKET}/${PREFIX}" "$RESTORE_ROOT/data/" --region eu-central-1 --only-show-errors
test -s "$RESTORE_ROOT/data/PG_VERSION" || { echo 'Backup is missing PG_VERSION' >&2; exit 1; }
chown -R postgres:postgres "$RESTORE_ROOT/data"
cat >"$RESTORE_ROOT/pg_hba.conf" <<'HBA'
local all all trust
host all all 127.0.0.1/32 trust
HBA
chown postgres:postgres "$RESTORE_ROOT/pg_hba.conf"
chmod 0600 "$RESTORE_ROOT/pg_hba.conf"
sudo -u postgres "$PG_CTL" -D "$RESTORE_ROOT/data" \
  -o "-p 55432 -c listen_addresses=127.0.0.1 -c hba_file=$RESTORE_ROOT/pg_hba.conf -c archive_mode=off" \
  -l "$RESTORE_ROOT/postgres.log" start
sudo -u postgres "$PSQL" -X -h 127.0.0.1 -p 55432 -U postgres -d postgres \
  -v ON_ERROR_STOP=1 -c "SELECT now(), pg_is_in_recovery(), current_setting('server_version')"
sudo -u postgres "$PG_CTL" -D "$RESTORE_ROOT/data" -m fast stop
END_EPOCH=$(date +%s)
echo "restore_test_elapsed_seconds=$((END_EPOCH-START_EPOCH))"
echo 'Restore test passed only if SELECT succeeded and the temporary server stopped cleanly.'
