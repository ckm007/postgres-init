#!/usr/bin/env bash
# Tear down everything created by mosip-postgres-setup.sh.
#
# Usage:
#   ./mosip-postgres-delete.sh               # interactive: shows what will be removed, asks to confirm
#   YES=1 ./mosip-postgres-delete.sh         # no prompt
#   KEEP_DATA=1 ./mosip-postgres-delete.sh   # remove container + network, KEEP the data volume
#   KEEP_NETWORK=1 ./mosip-postgres-delete.sh
#   PRUNE_IMAGES=1 ./mosip-postgres-delete.sh  # also remove postgres and postgres-init images
#   ONLY_DBS="mosip_ida mosip_pms" ./mosip-postgres-delete.sh   # just drop these DBs, nothing else
#   ONLY_DBS="mosip_master" ROLES="masteruser" ./mosip-postgres-delete.sh   # ...and drop the named roles too
#
# Same overrides as the setup script: NET, PG_NAME, PG_IMAGE, PG_VOLUME, INIT_IMAGE, LOG_DIR.

set -uo pipefail

NET="${NET:-mosip-net}"
PG_NAME="${PG_NAME:-mosip-postgres}"
PG_IMAGE="${PG_IMAGE:-postgres:16}"
PG_VOLUME="${PG_VOLUME:-mosip-pgdata}"
INIT_IMAGE="${INIT_IMAGE:-mosipid/postgres-init:1.3.0}"
LOG_DIR="${LOG_DIR:-/tmp/mosip-db-init-logs}"
YES="${YES:-0}"
KEEP_DATA="${KEEP_DATA:-0}"
KEEP_NETWORK="${KEEP_NETWORK:-0}"
PRUNE_IMAGES="${PRUNE_IMAGES:-0}"
ONLY_DBS="${ONLY_DBS:-}"
ROLES="${ROLES:-}"

if docker info >/dev/null 2>&1; then DOCKER="docker"; else DOCKER="sudo docker"; fi
say() { printf '\n\033[1m%s\033[0m\n' "$*"; }

confirm() {
  [ "$YES" = "1" ] && return 0
  read -r -p "Type 'yes' to continue: " ans
  [ "$ans" = "yes" ]
}

# ---------- mode: drop only specific DBs ----------
if [ -n "$ONLY_DBS" ]; then
  say "Will DROP these databases on $PG_NAME: $ONLY_DBS"
  confirm || { echo "aborted"; exit 1; }
  failed=""
  for DB in $ONLY_DBS; do
    echo "dropping $DB"
    $DOCKER exec "$PG_NAME" psql -U postgres -v ON_ERROR_STOP=0 -c \
      "select pg_terminate_backend(pid) from pg_stat_activity where datname='$DB' and pid<>pg_backend_pid();" >/dev/null 2>&1
    if $DOCKER exec "$PG_NAME" psql -U postgres -c "DROP DATABASE IF EXISTS \"$DB\";"; then
      rm -f "$LOG_DIR/init_${DB}.log"
    else
      failed+=" $DB"
    fi
  done
  if [ -n "$ROLES" ]; then
    for R in $ROLES; do
      $DOCKER exec "$PG_NAME" psql -U postgres -c "DROP ROLE IF EXISTS \"$R\";" || failed+=" role:$R"
    done
  else
    echo
    echo "Roles are not dropped automatically (names are set by each repo's db_scripts)."
    echo "List them:  $DOCKER exec $PG_NAME psql -U postgres -c '\\du'"
    echo "Drop some:  re-run with ROLES=\"role1 role2\" set, or run DROP ROLE manually."
  fi
  say "Remaining databases"
  $DOCKER exec "$PG_NAME" psql -U postgres -tAc \
    "select datname from pg_database where datname like 'mosip\_%' or datname like 'inji\_%' order by 1"
  [ -z "$failed" ] || { echo "ERROR: could not drop:$failed (is $PG_NAME running?)"; exit 1; }
  exit 0
fi

# ---------- full teardown: show plan ----------
say "This will remove:"
echo " - container : $PG_NAME"
[ "$KEEP_DATA"    = "1" ] && echo " - volume    : (kept) $PG_VOLUME" || echo " - volume    : $PG_VOLUME  <-- ALL DATABASES AND DATA"
[ "$KEEP_NETWORK" = "1" ] && echo " - network   : (kept) $NET"      || echo " - network   : $NET"
echo " - logs      : $LOG_DIR"
[ "$PRUNE_IMAGES" = "1" ] && echo " - images    : $PG_IMAGE, $INIT_IMAGE"

if $DOCKER volume inspect "$PG_VOLUME" >/dev/null 2>&1; then
  echo
  echo "volume path: $($DOCKER volume inspect "$PG_VOLUME" --format '{{.Mountpoint}}')"
fi

confirm || { echo "aborted"; exit 1; }

# ---------- leftover containers on the network, such as init and upgrade jobs; containers elsewhere are left alone ----------
stray=$($DOCKER network inspect "$NET" --format '{{range $id, $c := .Containers}}{{$c.Name}}{{"\n"}}{{end}}' 2>/dev/null |
          grep -vx "$PG_NAME" | grep -v '^$' | sort -u)
if [ -n "$stray" ]; then
  say "Removing leftover containers"
  echo "$stray" | sed 's/^/  /'
  $DOCKER rm -f $stray >/dev/null
fi

# ---------- container ----------
say "Container"
if $DOCKER ps -a --format '{{.Names}}' | grep -qx "$PG_NAME"; then
  $DOCKER rm -f "$PG_NAME" >/dev/null && echo "removed $PG_NAME"
else
  echo "not present"
fi

# ---------- volume ----------
say "Volume"
if [ "$KEEP_DATA" = "1" ]; then
  echo "kept $PG_VOLUME (KEEP_DATA=1)"
elif $DOCKER volume inspect "$PG_VOLUME" >/dev/null 2>&1; then
  $DOCKER volume rm "$PG_VOLUME" >/dev/null && echo "removed $PG_VOLUME"
else
  echo "not present"
fi

# ---------- network ----------
say "Network"
if [ "$KEEP_NETWORK" = "1" ]; then
  echo "kept $NET (KEEP_NETWORK=1)"
elif $DOCKER network inspect "$NET" >/dev/null 2>&1; then
  if $DOCKER network rm "$NET" >/dev/null 2>&1; then
    echo "removed $NET"
  else
    echo "could not remove $NET; other containers are still attached:"
    $DOCKER network inspect "$NET" --format '{{range .Containers}}  {{.Name}}{{"\n"}}{{end}}'
  fi
else
  echo "not present"
fi

# ---------- logs ----------
say "Logs"
if [ -d "$LOG_DIR" ]; then rm -rf "$LOG_DIR" && echo "removed $LOG_DIR"; else echo "not present"; fi

# ---------- images ----------
if [ "$PRUNE_IMAGES" = "1" ]; then
  say "Images"
  $DOCKER rmi "$PG_IMAGE" "$INIT_IMAGE" 2>&1 | sed 's/^/  /' || true
fi

say "Done. Verify:"
echo "  $DOCKER ps -a | grep $PG_NAME"
echo "  $DOCKER volume ls | grep $PG_VOLUME"
echo "  $DOCKER network ls | grep $NET"
echo
echo "Fresh start: ./mosip-postgres-setup.sh"
