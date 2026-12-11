#!/bin/bash
set -Eeuo pipefail

if [[ $# -ne 1 || ! "$1" =~ ^[0-9]+$ ]]; then
  echo "Usage: sudo $0 <outage-start-epoch-seconds>" >&2
  exit 2
fi
OUTAGE_START=$1
PG_CTL=$(command -v pg_ctl)
PSQL=$(command -v psql)
echo 'Before continuing, fence/stop the old primary to prevent split brain.'
read -r -p 'Confirm old primary is fenced (type FENCED): ' CONFIRM
[[ "$CONFIRM" == FENCED ]] || { echo 'Aborted; old primary fencing is mandatory.' >&2; exit 1; }
IS_STANDBY=$(sudo -u postgres "$PSQL" -XAt -d postgres -c 'SELECT pg_is_in_recovery()')
[[ "$IS_STANDBY" == t ]] || { echo 'This server is not a standby; refusing promotion.' >&2; exit 1; }
PROMOTE_START=$(date +%s)
sudo -u postgres "$PG_CTL" -D /var/lib/pgsql/data promote
for attempt in $(seq 1 120); do
  [[ "$(sudo -u postgres "$PSQL" -XAt -d postgres -c 'SELECT pg_is_in_recovery()')" == f ]] && break
  sleep 1
done
[[ "$(sudo -u postgres "$PSQL" -XAt -d postgres -c 'SELECT pg_is_in_recovery()')" == f ]] || { echo 'Promotion did not complete' >&2; exit 1; }
echo "promotion_elapsed_seconds=$(($(date +%s)-PROMOTE_START))"
echo 'Now repoint the application to this promoted node and run its /readyz/write-read smoke test.'
read -r -p 'Press Enter only after application connectivity and the smoke test are restored: '
RECOVERY_END=$(date +%s)
echo "measured_rto_seconds=$((RECOVERY_END-OUTAGE_START))"
if (( RECOVERY_END-OUTAGE_START <= 1800 )); then echo 'rto_target=within_30_minutes'; else echo 'rto_target=exceeded_30_minutes'; fi
