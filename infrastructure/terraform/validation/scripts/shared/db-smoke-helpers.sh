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

run_admin_api_crud_smoke() {
  local base_url="$1"
  local db_host="$2"
  local normalized
  local suffix
  local table_name
  local layer_name
  local service_name
  local connection_name
  local connection_id=""
  local layer_id=""
  local query_url
  local query_response
  local feature_count=0
  local create_connection_payload
  local publish_layer_payload
  local create_connection_response
  local publish_layer_response

  normalized="$(normalize_base_url "$base_url")"
  suffix="$(date -u +%m%d%H%M%S)$RANDOM"
  table_name="smoke_${suffix}"
  layer_name="Smoke Layer ${suffix}"
  service_name="smoke${suffix}"
  connection_name="smoke-conn-${suffix}"

  cleanup_smoke() {
    trap - RETURN
    local had_errexit=false
    if [[ $- == *e* ]]; then
      had_errexit=true
    fi
    set +e

    cleanup_admin_smoke_resources \
      "${db_host:-}" "${table_name:-}" "${layer_id:-}" \
      "${service_name:-}" "${connection_id:-}" "${normalized:-}"

    if [[ "$had_errexit" == "true" ]]; then
      set -e
    fi
  }

  trap cleanup_smoke RETURN

  run_db_sql "$db_host" "
    CREATE TABLE public.${table_name} (
      id SERIAL PRIMARY KEY,
      name TEXT NOT NULL,
      population INTEGER,
      geom geometry(Point, 4326) NOT NULL
    );
    INSERT INTO public.${table_name} (name, population, geom)
    VALUES ('Smoke Feature', 1, ST_SetSRID(ST_Point(1, 1), 4326));
  "

  create_connection_payload="$(cat <<JSON
{"name":"$(json_escape "$connection_name")","description":"Terraform smoke test connection","host":"$(json_escape "$db_host")","port":5432,"databaseName":"honua","username":"honua","password":"$(json_escape "$DB_PASSWORD_EFFECTIVE")","sslRequired":true,"sslMode":"Require"}
JSON
)"

  create_connection_response="$(curl -fsS --max-time 20 -X POST \
    -H "Content-Type: application/json" \
    -H "X-API-Key: $HONUA_ADMIN_PASSWORD" \
    -d "$create_connection_payload" \
    "${normalized}/api/v1/admin/connections")"

  connection_id="$(extract_json_string_field "$create_connection_response" "connectionId")"
  if [[ -z "$connection_id" ]]; then
    log_error "Admin CRUD smoke failed: could not parse connectionId from create response"
    return 1
  fi

  publish_layer_payload="$(cat <<JSON
{"schema":"public","table":"$(json_escape "$table_name")","layerName":"$(json_escape "$layer_name")","description":"Terraform smoke test layer","geometryColumn":"geom","geometryType":"Point","srid":4326,"primaryKey":"id","fields":["id","name","population"],"serviceName":"$(json_escape "$service_name")","enabled":true}
JSON
)"

  publish_layer_response="$(curl -fsS --max-time 20 -X POST \
    -H "Content-Type: application/json" \
    -H "X-API-Key: $HONUA_ADMIN_PASSWORD" \
    -d "$publish_layer_payload" \
    "${normalized}/api/v1/admin/connections/${connection_id}/layers")"

  layer_id="$(extract_json_number_field "$publish_layer_response" "layerId")"
  if [[ -z "$layer_id" ]]; then
    log_error "Admin CRUD smoke failed: could not parse layerId from publish response"
    return 1
  fi

  run_db_sql "$db_host" "
    INSERT INTO features (layer_id, geometry, attributes)
    VALUES (
      ${layer_id},
      ST_SetSRID(ST_Point(1, 1), 4326),
      jsonb_build_object('id', 1, 'name', 'Smoke Feature', 'population', 1)
    );
  "

  query_url="${normalized}/rest/services/${service_name}/FeatureServer/${layer_id}/query?where=1%3D1&outFields=id,name,population&f=pjson"
  query_response="$(curl -fsS --max-time 20 \
    -H "X-API-Key: $HONUA_ADMIN_PASSWORD" \
    "$query_url")"

  if command -v jq >/dev/null 2>&1; then
    feature_count="$(printf '%s' "$query_response" | jq -r '(.features // []) | length' 2>/dev/null || echo 0)"
  else
    feature_count="$(printf '%s' "$query_response" | tr -d '\n\r' | grep -o '"attributes":' | wc -l | tr -d ' ')"
  fi

  if [[ -z "$feature_count" || "$feature_count" == "0" ]]; then
    log_error "Admin CRUD smoke failed: query returned no features"
    return 1
  fi

  log_info "Admin CRUD/query smoke passed for $normalized (service=${service_name}, layerId=${layer_id}, features=${feature_count})"
}
