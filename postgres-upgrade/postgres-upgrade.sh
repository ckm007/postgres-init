#!/bin/bash
# Upgrades (or rolls back) one database from DB_CURRENT_VERSION to DB_TARGET_VERSION: fetches its
# db_upgrade_scripts/ from git, works out the hops with db-hops.sh, and runs them in order.
# Set PLAN_ONLY=true to print the hops without running them.

set -euo pipefail

die() { echo "ERROR: $*" >&2; exit 1; }

for var in GIT_REPO_URL GIT_BRANCH DB_SCRIPTS_DIR DB_CURRENT_VERSION DB_TARGET_VERSION; do
  [ -n "${!var:-}" ] || die "$var is not set"
done
if [ "${PLAN_ONLY:-}" != true ]; then
  for var in DB_SERVERIP DB_PORT SU_USER SU_USER_PWD; do
    [ -n "${!var:-}" ] || die "$var is not set"
  done
fi

# upgrade.sh reads these
export ACTION="${ACTION:-upgrade}"
export MOSIP_DB_NAME="$DB_SCRIPTS_DIR"   # the upgrade SQL hardcodes the DB name, which is also the folder name

hops_script="$(cd "$(dirname "$0")" && pwd)/db-hops.sh"

echo "Cloning $GIT_BRANCH of repo $GIT_REPO_URL for $MOSIP_DB_NAME db_upgrade_scripts"
export GIT_TERMINAL_PROMPT=0
clone_dir="$(mktemp -d)"
git clone --quiet --depth 1 --branch "$GIT_BRANCH" --no-checkout --filter=blob:none "$GIT_REPO_URL" "$clone_dir"
cd "$clone_dir"
git sparse-checkout init --cone
git sparse-checkout set "db_upgrade_scripts/$DB_SCRIPTS_DIR"
git checkout --quiet
echo "Using commit $(git rev-parse HEAD)"

scripts_dir="$clone_dir/db_upgrade_scripts/$DB_SCRIPTS_DIR"
[ -f "$scripts_dir/upgrade.sh" ] || die "db_upgrade_scripts/$DB_SCRIPTS_DIR/upgrade.sh not found in $GIT_REPO_URL ($GIT_BRANCH)"
cd "$scripts_dir"

# All hops are known before the database is touched, so a missing one can't leave it half upgraded.
hops="$(bash "$hops_script" sql "$DB_CURRENT_VERSION" "$DB_TARGET_VERSION" "$ACTION")"
echo "Hops for $ACTION of $MOSIP_DB_NAME from $DB_CURRENT_VERSION to $DB_TARGET_VERSION:"
while read -r from to; do echo "  sql/${from}_to_${to}_${ACTION}.sql"; done <<< "$hops"

if [ "${PLAN_ONLY:-}" = true ]; then
  echo "PLAN_ONLY is set: nothing was run."
  exit 0
fi

version="$DB_CURRENT_VERSION"
while read -r CURRENT_VERSION UPGRADE_VERSION; do
  export CURRENT_VERSION UPGRADE_VERSION
  echo "=== $MOSIP_DB_NAME: ${CURRENT_VERSION}_to_${UPGRADE_VERSION}_${ACTION}.sql"
  bash upgrade.sh < /dev/null || die "$MOSIP_DB_NAME failed at ${CURRENT_VERSION}_to_${UPGRADE_VERSION}_${ACTION}.sql. Earlier hops are done, and this one
may be partly applied. Check the database; once it is cleanly at $version, set currentVersion to $version and run again."
  if [ "$ACTION" = upgrade ]; then version="$UPGRADE_VERSION"; else version="$CURRENT_VERSION"; fi
done <<< "$hops"

echo "$MOSIP_DB_NAME is now at $version. Check the logs above for warnings."
