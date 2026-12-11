#!/bin/bash
set -Eeuo pipefail
PSQL=$(command -v psql)
AS_POSTGRES=(sudo -u postgres "$PSQL" -X -v ON_ERROR_STOP=1 -d postgres)

"${AS_POSTGRES[@]}" -c "SELECT rolname, rolsuper, rolcreaterole, rolcreatedb, rolreplication FROM pg_roles WHERE rolname IN ('admin','app_rw','app_ro','replicator') ORDER BY rolname"
"${AS_POSTGRES[@]}" -c "SELECT has_schema_privilege('app_rw','public','CREATE') AS app_rw_can_create_schema, has_database_privilege('app_rw','campus','CREATE') AS app_rw_can_create_database, has_schema_privilege('app_ro','public','CREATE') AS app_ro_can_create_schema"

BAD_ROLE_ATTRIBUTES=$("${AS_POSTGRES[@]}" -At -c "SELECT count(*) FROM pg_roles WHERE (rolname='admin' AND (rolsuper OR rolreplication OR NOT rolcreaterole OR NOT rolcreatedb OR rolbypassrls)) OR (rolname IN ('app_rw','app_ro') AND (rolsuper OR rolcreaterole OR rolcreatedb OR rolreplication OR rolbypassrls)) OR (rolname='replicator' AND (rolsuper OR rolcreaterole OR rolcreatedb OR NOT rolreplication OR rolbypassrls))")
[[ "$BAD_ROLE_ATTRIBUTES" == 0 ]] || { echo "FAIL: $BAD_ROLE_ATTRIBUTES role attribute policies are incorrect" >&2; exit 1; }
echo 'PASS: role attributes match the least-privilege policy'

APP_RW_CREATE=$("${AS_POSTGRES[@]}" -At -c "SELECT has_schema_privilege('app_rw','public','CREATE')")
APP_RW_DB_CREATE=$("${AS_POSTGRES[@]}" -At -c "SELECT has_database_privilege('app_rw','campus','CREATE')")
[[ "$APP_RW_CREATE" == f && "$APP_RW_DB_CREATE" == f ]] || { echo 'FAIL: app_rw has schema or database CREATE privilege' >&2; exit 1; }
echo 'PASS: app_rw cannot create schemas or databases'

TABLE_COUNT=$("${AS_POSTGRES[@]}" -At -c "SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='public' AND c.relkind IN ('r','p')")
MISSING_RW_DML=$("${AS_POSTGRES[@]}" -At -c "SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='public' AND c.relkind IN ('r','p') AND NOT (has_table_privilege('app_rw',c.oid,'SELECT') AND has_table_privilege('app_rw',c.oid,'INSERT') AND has_table_privilege('app_rw',c.oid,'UPDATE') AND has_table_privilege('app_rw',c.oid,'DELETE'))")
MISSING_RO_SELECT=$("${AS_POSTGRES[@]}" -At -c "SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='public' AND c.relkind IN ('r','p') AND NOT has_table_privilege('app_ro',c.oid,'SELECT')")
[[ "$MISSING_RW_DML" == 0 && "$MISSING_RO_SELECT" == 0 ]] || { echo "FAIL: rw_missing=$MISSING_RW_DML ro_missing=$MISSING_RO_SELECT" >&2; exit 1; }
echo "PASS: app_rw DML and app_ro SELECT grants cover $TABLE_COUNT tables"

if "${AS_POSTGRES[@]}" -c "CREATE ROLE m3_weak_password_probe LOGIN PASSWORD 'short'"; then
  "${AS_POSTGRES[@]}" -c 'DROP ROLE m3_weak_password_probe' >/dev/null
  echo 'FAIL: a password shorter than 15 characters was accepted' >&2
  exit 1
else
  echo 'PASS: a password shorter than 15 characters was rejected'
fi

if "${AS_POSTGRES[@]}" -c 'SET ROLE app_rw; CREATE TABLE public.m3_privilege_probe(id integer)'; then
  "${AS_POSTGRES[@]}" -c 'DROP TABLE public.m3_privilege_probe' >/dev/null
  echo 'FAIL: app_rw was able to create a table' >&2
  exit 1
else
  echo 'PASS: app_rw cannot create tables'
fi

if "${AS_POSTGRES[@]}" -c "SET ROLE app_rw; CREATE ROLE m3_privilege_probe LOGIN PASSWORD 'probe-password-longer-than-15'"; then
  "${AS_POSTGRES[@]}" -c 'DROP ROLE m3_privilege_probe' >/dev/null
  echo 'FAIL: app_rw was able to create a role' >&2
  exit 1
else
  echo 'PASS: app_rw cannot create roles'
fi

DENIED_WRITES=$("${AS_POSTGRES[@]}" -At -c "SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='public' AND c.relkind IN ('r','p') AND (has_table_privilege('app_ro',c.oid,'INSERT') OR has_table_privilege('app_ro',c.oid,'UPDATE') OR has_table_privilege('app_ro',c.oid,'DELETE'))")
[[ "$DENIED_WRITES" == 0 ]] || { echo "FAIL: app_ro has write rights on $DENIED_WRITES application tables" >&2; exit 1; }
echo 'PASS: app_ro has no INSERT/UPDATE/DELETE grants on current application tables'
