#!/usr/bin/env bash
# Local test of the postgres-upgrade Docker image: runs it for each database in upgrade.csv, against the Postgres
# made by mosip-postgres-setup.sh, then summarises the logs.
#
# The databases must be at the from version of their first line in upgrade.csv. mosip-postgres-setup.sh sets them
# up at MOSIP 1.2.1.0 versions, so make upgrade.csv from that release:
#   ../list-hops.sh -o upgrade.csv -t 1.2.1.0 all -t 1.2.1.1
#
# Usage:
#   ./mosip-postgres-upgrade.sh                          # build the image from ../ and upgrade every DB in upgrade.csv
#   PLAN_ONLY=1 ./mosip-postgres-upgrade.sh              # only check upgrade.csv and that the SQL files exist
#   ONLY="mosip_master mosip_ida" ./mosip-postgres-upgrade.sh   # only these DBs
#   CSV=/path/to/upgrade.csv ./mosip-postgres-upgrade.sh
#   BRANCHES="mosip_keymgr=release-1.4.x" ./mosip-postgres-upgrade.sh   # fetch a DB's scripts from this branch,
#                                                         # not from the tag of its newest version
#   IMAGE=mosipdev/postgres-upgrade:develop BUILD=0 ./mosip-postgres-upgrade.sh   # test a published image
#
# Same overrides as the setup script: NET, PG_NAME, SU_PWD, DBUSER_PWD, and LOG_DIR for this script's logs.
# Snapshot before upgrading, to be able to run it again: docker stop mosip-postgres, then copy the volume, or
# re-run mosip-postgres-setup.sh with FORCE=1.

set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
NET="${NET:-mosip-net}"
PG_NAME="${PG_NAME:-mosip-postgres}"
SU_PWD="${SU_PWD:-mosip@123}"
DBUSER_PWD="${DBUSER_PWD:-mosip@123}"
CSV="${CSV:-$here/upgrade.csv}"
IMAGE="${IMAGE:-mosip-postgres-upgrade:local}"
BUILD="${BUILD:-1}"
PLAN_ONLY="${PLAN_ONLY:-0}"
ONLY="${ONLY:-}"
BRANCHES="${BRANCHES:-}"
LOG_DIR="${LOG_DIR:-/tmp/mosip-db-upgrade-logs}"
VALUES="$here/../../helm/postgres-upgrade/values.yaml"   # repo of each database, as the chart has it

if [ -n "${DOCKER:-}" ]; then :; elif docker info >/dev/null 2>&1; then DOCKER="docker"; else DOCKER="sudo docker"; fi
# Ask for the sudo password now, not in the middle of the build
case "$DOCKER" in sudo*) sudo -v || exit 1 ;; esac
# Ctrl-C stops the whole run, not just the database being upgraded
trap 'echo; echo "Interrupted: stopping. Logs: $LOG_DIR"; $DOCKER ps -q --filter name=mosip-upgrade- | xargs -r $DOCKER rm -f >/dev/null 2>&1; exit 130' INT TERM
say() { printf '\n\033[1m%s\033[0m\n' "$*"; }
die() { echo "ERROR: $*" >&2; exit 1; }

# ---------- 1. checks ----------
[ -s "$CSV" ] || die "$CSV is missing or empty. Make it with: ../list-hops.sh -o $CSV -t 1.2.1.0 all -t <target>"
[ -f "$VALUES" ] || die "$VALUES not found"
if [ "$PLAN_ONLY" != "1" ]; then
  [ "$($DOCKER inspect -f '{{.State.Running}}' "$PG_NAME" 2>/dev/null)" = "true" ] ||
    die "Postgres container $PG_NAME is not running. Run ./mosip-postgres-setup.sh first."
fi

# databases in upgrade.csv, in order, with their repo and whether the chart enables them: "db repo enabled"
dbs="$(python3 - "$CSV" "$VALUES" <<'EOF'
import sys, yaml
values = yaml.safe_load(open(sys.argv[2]))["databases"]
seen = []
for line in open(sys.argv[1]):
    fields = "".join(line.split()).split(",")
    if len(fields) == 4 and fields[0] not in seen:
        seen.append(fields[0])
for db in seen:
    v = values.get(db)
    print(db, v["repoUrl"] if v else "-", str(v.get("enabled", True)).lower() if v else "unknown")
EOF
)" || die "could not read $CSV or $VALUES"
[ -n "$dbs" ] || die "no lines of the form <db>,<from>,<to>,<upgrade|rollback> in $CSV"

# ---------- 2. image ----------
if [ "$BUILD" = "1" ]; then
  say "[1/3] Building $IMAGE from $(cd "$here/.." && pwd)"
  $DOCKER build -q -t "$IMAGE" "$here/.." >/dev/null || die "could not build $IMAGE"
  echo done
else
  say "[1/3] Using image $IMAGE"
  $DOCKER pull "$IMAGE" >/dev/null 2>&1 || $DOCKER image inspect "$IMAGE" >/dev/null || die "no image $IMAGE"
fi

# ---------- 3. run ----------
# upgrade, rollback, or both if the CSV has some of each; "plan-" in front with PLAN_ONLY=1
mode="$(tr -d ' \t\r' < "$CSV" | awk -F, 'NF == 4 { print $4 }' | sort -u | paste -sd+ -)"
[ "$PLAN_ONLY" = "1" ] && mode="plan-$mode"
say "[2/3] Running postgres-upgrade ($mode) for each DB in $CSV (logs in $LOG_DIR)"
mkdir -p "$LOG_DIR"
# A full run replaces the logs of the last one. With ONLY, the other databases' logs are kept.
[ -n "$ONLY" ] || rm -f "$LOG_DIR"/"$mode"_*.log
results=()
while read -r db repo enabled; do
  if [ -n "$ONLY" ] && ! [[ " $ONLY " == *" $db "* ]]; then continue; fi
  log="$LOG_DIR/${mode}_${db}.log"
  if [ "$enabled" = "unknown" ]; then results+=("$db|FAIL|not in values.yaml of the chart|$log"); echo "FAIL  $db (not in the chart)"; continue; fi
  if [ "$enabled" = "false" ]; then results+=("$db|SKIP|enabled: false in the chart|-"); echo "SKIP  $db (enabled: false)"; continue; fi
  branch=""
  for b in $BRANCHES; do [ "${b%%=*}" = "$db" ] && branch="${b#*=}"; done
  echo "RUN   $db${branch:+ (branch $branch)}"
  start=$SECONDS
  # Service repos disagree on the name of the DB user's password, so set both
  # Read-only, with a writable /tmp only, as in the chart
  $DOCKER run --rm --name "mosip-upgrade-$db" --network "$NET" --read-only --tmpfs /tmp -e HOME=/tmp \
    -e GIT_REPO_URL="$repo" \
    -e GIT_BRANCH="$branch" \
    -e DB_SCRIPTS_DIR="$db" \
    -e UPGRADE_CSV="$(cat "$CSV")" \
    -e PLAN_ONLY="$([ "$PLAN_ONLY" = "1" ] && echo true || echo false)" \
    -e DB_SERVERIP="$PG_NAME" \
    -e DB_PORT=5432 \
    -e SU_USER=postgres \
    -e SU_USER_PWD="$SU_PWD" \
    -e DB_USER_PWD="$DBUSER_PWD" \
    -e DBUSER_PWD="$DBUSER_PWD" \
    "$IMAGE" >"$log" 2>&1 </dev/null
  rc=$?
  # The hops it listed, as "1.3.0 -> 1.3.1 -> 1.3.2"
  route="$(sed -nE 's#^  sql/(.+)_to_(.+)_(upgrade|rollback)\.sql$#\1 \2 \3#p' "$log" |
    awk '$3 == "upgrade" { r = (NR == 1 ? $1 : r) " -> " $2 } $3 == "rollback" { r = (NR == 1 ? $2 : r) " -> " $1 } END { print r }')"
  sql_errors="$(grep -cE '(^|psql:.*: )(ERROR|FATAL):' "$log")"
  no_rollback="$(grep -c "^WARNING: this hop can't be rolled back" "$log")"
  hops_run="$(grep -c '^=== ' "$log")"
  empty="$(grep -c 'Queries not required' "$log")"   # the hop's SQL file has nothing to run
  [ "$empty" -eq 0 ] || route+="   ($empty of $hops_run hops had no SQL to run)"
  if [ $rc -ne 0 ]; then status=FAIL; detail="$(grep -m1 -E '^ERROR:|fatal:' "$log" || tail -n 1 "$log")"
  elif [ "$sql_errors" -gt 0 ]; then status=FAIL; detail="$sql_errors SQL errors"
  elif [ "$no_rollback" -gt 0 ]; then status=WARN; detail="$no_rollback hops have no rollback script: $route"
  else status=PASS; detail="$route"; fi
  echo "      $status in $((SECONDS - start))s"
  results+=("$db|$status|$detail|$log")
done <<<"$dbs"

# ---------- 4. summary ----------
say "[3/3] Summary ($mode)"
printf '%-18s %-5s %s\n' DATABASE RESULT DETAIL
pass=0; fail=0; other=0
for r in "${results[@]}"; do
  IFS='|' read -r db status detail log <<<"$r"
  printf '%-18s %-5s %s\n' "$db" "$status" "$(cut -c1-150 <<<"$detail")"
  case $status in PASS) pass=$((pass + 1)) ;; FAIL) fail=$((fail + 1)) ;; *) other=$((other + 1)) ;; esac
done
echo
echo "passed: $pass   failed: $fail   warnings/skipped: $other"

if [ "$fail" -gt 0 ]; then
  say "Errors in the logs"
  for r in "${results[@]}"; do
    IFS='|' read -r db status detail log <<<"$r"
    [ "$status" = FAIL ] && [ -f "$log" ] || continue
    echo "--- $db ($log)"
    awk '/^=== /{last=$0} END{if (last) print last}' "$log" | sed 's/^/  last hop started: /'
    grep -m5 -E '^ERROR:|fatal:|(^|psql:.*: )(ERROR|FATAL):' "$log" | cut -c1-200 | sed 's/^/  /'
  done
  echo
  echo "Fix the cause, remove the hops that are done from $CSV, and run this again (ONLY=\"<db>\" for just that DB)."
fi
if [ "$PLAN_ONLY" != "1" ]; then
  say "Databases on server"
  $DOCKER exec "$PG_NAME" psql -U postgres -tAc "select datname from pg_database where datname like 'mosip\_%' order by 1"
fi
[ "$fail" -eq 0 ]
