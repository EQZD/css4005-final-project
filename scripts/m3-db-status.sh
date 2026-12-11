#!/bin/bash
set -Eeuo pipefail

# Run through Session Manager on a DB node. Local peer auth avoids passwords.
ROLE=$(sudo -u postgres psql -XAt -d postgres -c "SELECT pg_is_in_recovery()")
if [[ "$ROLE" == "t" ]]; then
  echo 'node_role=replica'
  sudo -u postgres psql -X -d postgres -c \
    "SELECT status, flushed_lsn, latest_end_lsn, latest_end_time, EXTRACT(EPOCH FROM (now()-latest_end_time))::int AS receive_delay_seconds FROM pg_stat_wal_receiver"
  sudo -u postgres psql -X -d postgres -c \
    "SELECT pg_last_wal_receive_lsn(), pg_last_wal_replay_lsn(), pg_last_xact_replay_timestamp(), EXTRACT(EPOCH FROM (now()-pg_last_xact_replay_timestamp()))::int AS replay_delay_seconds"
else
  echo 'node_role=primary'
  sudo -u postgres psql -X -d postgres -c \
    "SELECT application_name, client_addr, state, sync_state, sent_lsn, write_lsn, flush_lsn, replay_lsn, write_lag, flush_lag, replay_lag FROM pg_stat_replication"
fi
sudo systemctl --no-pager --full status postgresql m3-postgres-backup.timer || true
