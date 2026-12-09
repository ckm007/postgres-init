#!/usr/bin/env bash
# Complete local setup: docker network + Postgres + MOSIP DB init, at the DB versions of MOSIP 1.2.1.0
# (mosip-infra v1.2.1.0: most DBs at v1.3.0, mosip_pms at v1.2.2.2).
# To upgrade them, make upgrade.csv from the same release: ../list-hops.sh -o upgrade.csv -t 1.2.1.0 all -t <target>
#
# Usage:
#   ./mosip-postgres-setup.sh                 # setup everything, skip DBs that already exist
#   FORCE=1 ./mosip-postgres-setup.sh         # re-init all DBs (DROPS and recreates them)
#   ONLY="mosip_master mosip_ida" ./mosip-postgres-setup.sh   # init only these DBs
#   WITH_EXTRA=1 ./mosip-postgres-setup.sh    # also init esignet/toolkit/mock/inji DBs
#   RESET=1 ./mosip-postgres-setup.sh         # remove container AND data volume first (destroys all data)
#
# Override any default by exporting it first, e.g. SU_PWD='secret' DBUSER_PWD='secret2' ./mosip-postgres-setup.sh

set -uo pipefail

# ---------- config ----------
NET="${NET:-mosip-net}"
PG_NAME="${PG_NAME:-mosip-postgres}"
PG_IMAGE="${PG_IMAGE:-postgres:16}"
PG_PORT="${PG_PORT:-5432}"
PG_VOLUME="${PG_VOLUME:-mosip-pgdata}"   # unique name: RESET=1 and the delete script remove it
SU_PWD="${SU_PWD:-mosip@123}"          # postgres superuser password
DBUSER_PWD="${DBUSER_PWD:-mosip@123}"  # password given to every MOSIP DB user
INIT_IMAGE="${INIT_IMAGE:-mosipid/postgres-init:1.3.0}"
LOG_DIR="${LOG_DIR:-/tmp/mosip-db-init-logs}"
FORCE="${FORCE:-0}"
RESET="${RESET:-0}"
WITH_EXTRA="${WITH_EXTRA:-0}"
ONLY="${ONLY:-}"

# ---------- DB list: name|git repo|branch|dml flag ----------
DBS=(
  "mosip_master|https://github.com/mosip/admin-services.git|v1.3.0|1"
  "mosip_audit|https://github.com/mosip/audit-manager.git|v1.3.0|0"
  "mosip_keymgr|https://github.com/mosip/keymanager.git|v1.3.0|1"
  "mosip_kernel|https://github.com/mosip/commons.git|v1.3.0|0"
  "mosip_idmap|https://github.com/mosip/id-repository.git|v1.3.0|0"
  "mosip_prereg|https://github.com/mosip/pre-registration.git|v1.3.0|0"
  "mosip_idrepo|https://github.com/mosip/id-repository.git|v1.3.0|0"
  "mosip_ida|https://github.com/mosip/id-authentication.git|v1.3.0|1"
  "mosip_credential|https://github.com/mosip/id-repository.git|v1.3.0|0"
  "mosip_regprc|https://github.com/mosip/registration.git|v1.3.0|1"
  "mosip_pms|https://github.com/mosip/partner-management-services.git|v1.2.2.2|1"
  "mosip_hotlist|https://github.com/mosip/admin-services.git|v1.3.0|0"
  "mosip_resident|https://github.com/mosip/resident-services.git|v1.3.0|0"
  "mosip_otp|https://github.com/mosip/otp-manager.git|v1.3.0|0"
  "mosip_digitalcard|https://github.com/mosip/digital-card-service.git|v1.3.0|0"
)
EXTRA_DBS=(
  "mosip_esignet|https://github.com/mosip/esignet.git|v1.4.1|1"
  "mosip_toolkit|https://github.com/mosip/mosip-compliance-toolkit.git|v1.4.2|0"
  "mosip_mockidentitysystem|https://github.com/mosip/esignet-mock-services.git|v0.9.3|1"
  "inji_certify|https://github.com/mosip/inji-certify.git|v0.12.2|1"
  "inji_verify|https://github.com/mosip/inji-verify.git|v0.15.1|1"
  "inji_mimoto|https://github.com/mosip/mimoto.git|v0.19.2|1"
)
[ "$WITH_EXTRA" = "1" ] && DBS+=("${EXTRA_DBS[@]}")

# ---------- docker (use sudo only if needed) ----------
if docker info >/dev/null 2>&1; then DOCKER="docker"; else DOCKER="sudo docker"; fi
say() { printf '\n\033[1m%s\033[0m\n' "$*"; }

# ---------- 1. optional reset ----------
if [ "$RESET" = "1" ]; then
  say "RESET=1: removing container $PG_NAME and volume $PG_VOLUME"
  $DOCKER rm -f "$PG_NAME" >/dev/null 2>&1 || true
  $DOCKER volume rm "$PG_VOLUME" >/dev/null 2>&1 || true
fi

# ---------- 2. network ----------
say "[1/4] Docker network: $NET"
if $DOCKER network inspect "$NET" >/dev/null 2>&1; then
  echo "exists, reusing"
else
  $DOCKER network create "$NET"
fi

# ---------- 3. postgres ----------
say "[2/4] Postgres container: $PG_NAME ($PG_IMAGE)"
if $DOCKER ps -a --format '{{.Names}}' | grep -qx "$PG_NAME"; then
  # make sure it is on the right network and running
  if ! $DOCKER inspect -f '{{json .NetworkSettings.Networks}}' "$PG_NAME" | grep -q "\"$NET\""; then
    echo "attaching existing container to $NET"
    $DOCKER network connect "$NET" "$PG_NAME" || true
  fi
  $DOCKER start "$PG_NAME" >/dev/null
  echo "existing container started"
else
  $DOCKER run -d \
    --name "$PG_NAME" \
    --network "$NET" \
    -e POSTGRES_PASSWORD="$SU_PWD" \
    -p "$PG_PORT:5432" \
    -v "$PG_VOLUME:/var/lib/postgresql/data" \
    --restart unless-stopped \
    "$PG_IMAGE" >/dev/null
  echo "container created"
fi

printf 'waiting for postgres'
for i in $(seq 1 60); do
  # Over TCP: on first start, the temporary server that sets up the data directory answers only on the socket
  if $DOCKER exec "$PG_NAME" pg_isready -h 127.0.0.1 -U postgres >/dev/null 2>&1; then echo " ... ready"; break; fi
  printf '.'; sleep 2
  [ "$i" = "60" ] && { echo; echo "postgres did not become ready"; exit 1; }
done

# ---------- 4. init DBs ----------
say "[3/4] Pulling init image: $INIT_IMAGE"
$DOCKER pull "$INIT_IMAGE" >/dev/null && echo done

say "[4/4] Initialising databases (logs in $LOG_DIR)"
mkdir -p "$LOG_DIR"
ok=(); skipped=(); failed=()

db_exists() {
  [ "$($DOCKER exec "$PG_NAME" psql -U postgres -tAc "select 1 from pg_database where datname='$1'" 2>/dev/null)" = "1" ]
}

for entry in "${DBS[@]}"; do
  IFS='|' read -r DB REPO BRANCH DML <<<"$entry"

  if [ -n "$ONLY" ] && ! [[ " $ONLY " == *" $DB "* ]]; then continue; fi

  if [ "$FORCE" != "1" ] && db_exists "$DB"; then
    echo "SKIP  $DB (already exists; use FORCE=1 to recreate)"
    skipped+=("$DB"); continue
  fi

  echo "INIT  $DB  <- $REPO @ $BRANCH (dml=$DML)"
  if $DOCKER run --rm --network "$NET" \
      -e MOSIP_DB_NAME="$DB" \
      -e GIT_REPO_URL="$REPO" \
      -e GIT_BRANCH="$BRANCH" \
      -e DML_FLAG="$DML" \
      -e DB_SERVERIP="$PG_NAME" \
      -e DB_PORT=5432 \
      -e SU_USER=postgres \
      -e SU_USER_PWD="$SU_PWD" \
      -e DEFAULT_DB_NAME=postgres \
      -e DBUSER_PWD="$DBUSER_PWD" \
      "$INIT_IMAGE" >"$LOG_DIR/init_${DB}.log" 2>&1; then
    echo "  OK  $DB"; ok+=("$DB")
  else
    echo "  FAILED  $DB  (see $LOG_DIR/init_${DB}.log)"; failed+=("$DB")
  fi
done

# ---------- summary ----------
say "Summary"
echo "initialised: ${#ok[@]}   skipped: ${#skipped[@]}   failed: ${#failed[@]}"
[ ${#failed[@]} -gt 0 ] && echo "failed: ${failed[*]}"

say "Databases on server"
$DOCKER exec "$PG_NAME" psql -U postgres -tAc \
  "select datname from pg_database where datname like 'mosip\_%' or datname like 'inji\_%' order by 1"

say "Logs containing SQL errors (should be empty)"
grep -lE '(ERROR|FATAL):' "$LOG_DIR"/init_*.log 2>/dev/null || echo "none"

echo
echo "Connect:  psql -h localhost -p $PG_PORT -U postgres      (password: SU_PWD)"
echo "In-network host for other containers: $PG_NAME:5432 on network $NET"
[ ${#failed[@]} -eq 0 ]
