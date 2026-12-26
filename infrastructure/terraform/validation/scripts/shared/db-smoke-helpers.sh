#!/usr/bin/env bash
# Shared DB smoke helpers sourced by AWS and Azure integration scripts.

sql_escape() {
  printf '%s' "${1//\'/\'\'}"
}

run_db_sql() {
  local db_host="$1"
  local sql="$2"
  local sql_file

  sql_file="$(mktemp)"
  printf '%s\n' "$sql" > "$sql_file"

  if [[ "$USE_DOCKER_PG_TOOLS" == "true" ]]; then
    docker run --rm \
      -e PGPASSWORD="$DB_PASSWORD_EFFECTIVE" \
      -e PG_CONN="$(pg_conn "$db_host" "honua")" \
      -v "$sql_file:/tmp/smoke.sql:ro" \
      postgres:16-alpine \
      sh -c 'psql "$PG_CONN" -v ON_ERROR_STOP=1 -f /tmp/smoke.sql' >/dev/null
  else
    PGPASSWORD="$DB_PASSWORD_EFFECTIVE" \
      psql "$(pg_conn "$db_host" "honua")" -v ON_ERROR_STOP=1 -f "$sql_file" >/dev/null
  fi

  rm -f "$sql_file"
}

cleanup_admin_smoke_resources() {
  local cleanup_db_host="$1"
  local cleanup_table_name="$2"
  local cleanup_layer_id="$3"
  local cleanup_service_name="$4"
  local cleanup_connection_id="$5"
  local cleanup_normalized="$6"

  [[ -n "$cleanup_db_host" ]] || return 0

  run_db_sql "$cleanup_db_host" "DROP TABLE IF EXISTS public.${cleanup_table_name};" || true

  if [[ -n "$cleanup_layer_id" ]]; then
    run_db_sql "$cleanup_db_host" "
      DELETE FROM features WHERE layer_id = ${cleanup_layer_id};
      DELETE FROM honua.layer_fields WHERE layer_id = ${cleanup_layer_id};
      DELETE FROM honua.service_layers WHERE layer_id = ${cleanup_layer_id};
      DELETE FROM honua.layers WHERE layer_id = ${cleanup_layer_id};
    " || true
  fi

  run_db_sql "$cleanup_db_host" "DELETE FROM honua.services WHERE service_name = '$(sql_escape "$cleanup_service_name")';" || true

  if [[ -n "$cleanup_connection_id" ]]; then
    curl -sS --max-time 20 -X DELETE \
      -H "X-API-Key: $HONUA_ADMIN_PASSWORD" \
      "${cleanup_normalized}/api/v1/admin/connections/${cleanup_connection_id}" >/dev/null || true
  fi
}
