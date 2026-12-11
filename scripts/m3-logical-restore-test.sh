#!/bin/bash
set -Eeuo pipefail

if [[ $# -ne 2 ]]; then
  echo "Usage: sudo $0 <existing-bucket> <postgres/logical/UTC-timestamp/database.dump>" >&2
  exit 2
fi
BUCKET=$1
OBJECT_KEY=${2#/}
[[ "$OBJECT_KEY" == postgres/logical/*/*.dump ]] || {
  echo 'Object key must identify a logical backup below postgres/logical/.' >&2
  exit 2
}
command -v aws >/dev/null
RESTORE_ROOT=$(mktemp -d /var/lib/pgsql/restore-logical.XXXXXX)
chown postgres:postgres "$RESTORE_ROOT"
DB_NAME="m3_restore_$(date -u +%Y%m%d%H%M%S)_$$"
START_EPOCH=$(date +%s)
cleanup() {
  runuser -u postgres -- dropdb --if-exists "$DB_NAME" >/dev/null 2>&1 || true
  rm -rf "$RESTORE_ROOT"
}
trap cleanup EXIT

aws s3 cp "s3://${BUCKET}/${OBJECT_KEY}" "$RESTORE_ROOT/restore.dump" --region eu-central-1 --only-show-errors
chown postgres:postgres "$RESTORE_ROOT/restore.dump"
chmod 0600 "$RESTORE_ROOT/restore.dump"
runuser -u postgres -- createdb --template=template0 "$DB_NAME"
runuser -u postgres -- pg_restore --exit-on-error --no-owner --no-privileges \
  --dbname "$DB_NAME" "$RESTORE_ROOT/restore.dump"
ITEM_COUNT=$(runuser -u postgres -- psql -XAt -v ON_ERROR_STOP=1 -d "$DB_NAME" -c 'SELECT COUNT(*) FROM public.items')
[[ "$ITEM_COUNT" =~ ^[0-9]+$ ]] || { echo 'Could not verify restored item data.' >&2; exit 1; }
END_EPOCH=$(date +%s)
echo "restored_items=$ITEM_COUNT"
echo "logical_restore_elapsed_seconds=$((END_EPOCH-START_EPOCH))"
echo 'Logical restore test passed; the temporary database is dropped during cleanup.'
