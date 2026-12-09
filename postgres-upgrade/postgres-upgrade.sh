#!/bin/bash
# Upgrades (or rolls back) one database: fetches its db_upgrade_scripts/ from git, and runs the hops that
# UPGRADE_CSV lists for it, in order.
#
# UPGRADE_CSV has one hop per line: <database>,<from>,<to>,<upgrade|rollback>. That stands for the file
# <from>_to_<to>_<action>.sql. Lines for other databases are ignored.
#
# A database's lines are listed oldest first, for a rollback too: a rollback's lines are the upgrade's, with the
# action changed. An upgrade runs them from the top, and a rollback from the bottom, taking the database from the
# last line's <to> back to the first line's <from>.
#
# The scripts are fetched from GIT_BRANCH. If it isn't set, they are fetched from the tag of the newest version in
# the hops: v1.3.1 for an upgrade to 1.3.1, or for a rollback from it, as older tags don't have its scripts.
#
# Set PLAN_ONLY=true to check and print the hops without running them.

set -euo pipefail

die() { echo "ERROR: $*" >&2; exit 1; }

for var in GIT_REPO_URL DB_SCRIPTS_DIR UPGRADE_CSV; do
  [ -n "${!var:-}" ] || die "$var is not set"
done
if [ "${PLAN_ONLY:-}" != true ]; then
  for var in DB_SERVERIP DB_PORT SU_USER SU_USER_PWD; do
    [ -n "${!var:-}" ] || die "$var is not set"
  done
fi

export MOSIP_DB_NAME="$DB_SCRIPTS_DIR"   # the upgrade SQL hardcodes the DB name, which is also the folder name

# Everything is checked before the database is touched, so a mistake in the CSV can't leave it half upgraded.
# Each hop must start where the one before it ended, which also catches missing and repeated lines.
hops=""; ACTION=""; oldest=""; newest=""
while IFS=, read -r db from to action extra; do
  [ "$db" = "$MOSIP_DB_NAME" ] || continue
  line="$db,$from,$to,$action${extra:+,$extra}"
  if [ -z "$from" ] || [ -z "$to" ] || [ -n "$extra" ]; then die "upgrade.csv: '$line' is not <database>,<from>,<to>,<action>"; fi
  case "$action" in upgrade|rollback) ;; *) die "upgrade.csv: the action in '$line' must be upgrade or rollback" ;; esac
  [ "${ACTION:-$action}" = "$action" ] || die "upgrade.csv: $db has both upgrade and rollback lines"
  [ "${newest:-$from}" = "$from" ] || die "upgrade.csv: '$line' starts at $from, but the line before it for $db ends at $newest. \
List the lines oldest first, for a rollback too."
  ACTION="$action"; oldest="${oldest:-$from}"; newest="$to"
  hops+="${hops:+$'\n'}$from $to"
done <<< "$(tr -d ' \t\r' <<< "$UPGRADE_CSV")"
[ -n "$hops" ] || die "upgrade.csv has no lines for $MOSIP_DB_NAME"
export ACTION   # upgrade.sh reads it

# The hops in the order to run them, and the versions it goes from and to
if [ "$ACTION" = upgrade ]; then first_version="$oldest"; version="$newest"
else hops="$(tac <<< "$hops")"; first_version="$newest"; version="$oldest"; fi
GIT_BRANCH="${GIT_BRANCH:-v$newest}"

echo "Cloning $GIT_BRANCH of repo $GIT_REPO_URL for $MOSIP_DB_NAME db_upgrade_scripts"
export GIT_TERMINAL_PROMPT=0
clone_dir="$(mktemp -d)"
# Without --no-tags, old versions of git fetch every tag one by one, which takes minutes
git clone --quiet --depth 1 --no-tags --branch "$GIT_BRANCH" --no-checkout --filter=blob:none "$GIT_REPO_URL" "$clone_dir" ||
  die "could not clone $GIT_BRANCH of $GIT_REPO_URL. If there is no such tag, set the branch of $MOSIP_DB_NAME to one that has its scripts."
cd "$clone_dir"
git sparse-checkout init --cone
git sparse-checkout set "db_upgrade_scripts/$DB_SCRIPTS_DIR"
git checkout --quiet
echo "Using commit $(git rev-parse HEAD)"

scripts_dir="$clone_dir/db_upgrade_scripts/$DB_SCRIPTS_DIR"
[ -f "$scripts_dir/upgrade.sh" ] || die "db_upgrade_scripts/$DB_SCRIPTS_DIR/upgrade.sh not found in $GIT_REPO_URL ($GIT_BRANCH)"
cd "$scripts_dir"

echo "Hops for $ACTION of $MOSIP_DB_NAME from $first_version to $version:"
missing=""
while read -r from to; do
  file="sql/${from}_to_${to}_${ACTION}.sql"
  echo "  $file"
  [ -f "$file" ] || missing+=" $file"
done <<< "$hops"
[ -z "$missing" ] || die "not found in $GIT_REPO_URL ($GIT_BRANCH):$missing"

if [ "$ACTION" = upgrade ]; then
  while read -r from to; do
    rollback="sql/${from}_to_${to}_rollback.sql"
    [ -f "$rollback" ] || echo "WARNING: this hop can't be rolled back, as there is no $rollback"
  done <<< "$hops"
fi

if [ "${PLAN_ONLY:-}" = true ]; then
  echo "PLAN_ONLY is set: nothing was run."
  exit 0
fi

version="$first_version"
while read -r CURRENT_VERSION UPGRADE_VERSION; do
  export CURRENT_VERSION UPGRADE_VERSION
  echo "=== $MOSIP_DB_NAME: ${CURRENT_VERSION}_to_${UPGRADE_VERSION}_${ACTION}.sql"
  bash upgrade.sh < /dev/null || die "$MOSIP_DB_NAME failed at ${CURRENT_VERSION}_to_${UPGRADE_VERSION}_${ACTION}.sql. Earlier hops are done, and this one
may be partly applied. Check the database; once it is cleanly at $version, remove the lines of the hops that are done from
upgrade.csv (for a rollback, the last lines) and run again."
  if [ "$ACTION" = upgrade ]; then version="$UPGRADE_VERSION"; else version="$CURRENT_VERSION"; fi
done <<< "$hops"

echo "$MOSIP_DB_NAME is now at $version. Check the logs above for warnings."
