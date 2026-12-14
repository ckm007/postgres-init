#!/usr/bin/env bash
# Lists the hops that take a database from a version to the latest one, or to another version, as lines for
# upgrade.csv. With -r, lists the rollback hops back to an older version instead. The scripts are looked for in the
# tag of the newest version, as the upgrade job does, or in the latest release tag if no target is given.
## Usage: ./list-hops.sh [-r] [-o <file>] {-t <tag> | -b <branch>} <database|all> [{-t <tag> | -b <branch>}]
##
## The -t or -b before the database (or all) says where to start from, and the one after it where to go to.
## With -r, give the older version first, as in upgrade.csv and the SQL file names (the other order works too).
##
## With a database name, the tags are versions of that database (and of its repo):
##   -t <version> before it:   the version the database is at now. Needed.
##   -t <version> after it:    the version to go to. The scripts are read from its tag (v1.3.1).
##   -b <branch> after it:     go to the newest version in that branch of the repo, reading the scripts from it.
##   Neither after it:         go to the latest release of the repo.
##   Examples: ./list-hops.sh -t 1.3.0 mosip_kernel -t 1.3.1
##             ./list-hops.sh -t 1.3.0 mosip_kernel -b release-1.3.x
##             ./list-hops.sh -r -t 1.2.0.2 mosip_kernel -t 1.3.1
##
## With all, every database, the tags and branches are of mosip-infra: releases of the MOSIP platform. The version of
## each database is read from the postgres-init values there. Without a to release, each database goes to the latest
## release of its repo. The scripts are read from the tag of each to version.
##   Examples: ./list-hops.sh -t 1.2.0.1 all -t 1.2.1.1
##             ./list-hops.sh -t 1.2.1.0 all -b release-1.2.2.x
##             ./list-hops.sh -r -t 1.2.0.1 all -t 1.2.1.1
##
## Options:  -r          rollback: from the newer version back to the older one. Both are needed.
##           -o <file>   write the lines to the file (upgrade.csv), if no database has an ERROR
#
# Each database has its own versions: in MOSIP 1.2.1.0, most are at 1.3.0. For "all", they are looked up in the
# postgres-init values of the MOSIP release in mosip-infra, which don't know of any modular releases taken since.
#
# It marks a database CHECK where a developer may have missed a script: an upgrade hop without a rollback script, no
# hop to the latest release, or a hop that skips a release of the repo which has scripts of its own. A hop missing on
# the way to the target is an ERROR.
#
# A table of the results follows the lines. It goes to stderr, so this saves only the lines:
#   ./list-hops.sh -t 1.2.0.1 all -t 1.2.1.1 > upgrade.csv

set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
values="$here/../helm/postgres-upgrade/values.yaml"   # says which repo each database is in

usage() { grep '^##' "$0" | cut -c4- >&2; exit 1; }

# read_ref: reads -t or -b from the arguments into ref_kind (t or b) and ref ("v"-prefixed for a tag)
read_ref() {
  ref_kind=""; ref=""
  case "${1:-}" in
    -t) [ $# -ge 2 ] || usage; ref_kind=t; ref="v${2#v}"; shift_by=2 ;;
    -b) [ $# -ge 2 ] || usage; ref_kind=b; ref="$2"; shift_by=2 ;;
    *) shift_by=0 ;;
  esac
}

output=""; action=upgrade
while [ $# -gt 0 ]; do
  case "$1" in
    -r) action=rollback; shift ;;
    -o) [ $# -ge 2 ] || usage; output="$2"; shift 2 ;;
    *) break ;;
  esac
done
read_ref "$@"; shift "$shift_by"
from_kind="$ref_kind"; from_ref="$ref"
[ $# -ge 1 ] || usage
database="$1"; shift
read_ref "$@"; shift "$shift_by"
to_kind="$ref_kind"; to_ref="$ref"
[ $# -eq 0 ] || usage
[ -n "$from_kind" ] || { echo "ERROR: give where to start from, with -t or -b before $database" >&2; exit 1; }

scripts_ref=""   # where to read the scripts from, if not the tag of the newest version
if [ "$database" = all ]; then
  from_release="$from_ref"; to_release="$to_ref"
  from="$from_release"; to="$to_release"
else
  [ "$from_kind" = t ] || { echo "ERROR: give the version that $database is at now, with -t" >&2; exit 1; }
  from="${from_ref#v}"; to=""
  case "$to_kind" in
    t) to="${to_ref#v}" ;;
    b) [ "$action" = upgrade ] || { echo "ERROR: a rollback needs the version to roll back to, with -t" >&2; exit 1; }
       scripts_ref="$to_ref" ;;
  esac
fi
[ "$action" = upgrade ] || [ -n "$to" ] || { echo "ERROR: a rollback needs the version to roll back to" >&2; exit 1; }
export GIT_TERMINAL_PROMPT=0
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

repos() { awk '/^databases:/ { on = 1 } on && /^  [a-z_]+:/ { db = $1; sub(":", "", db) } on && /^    repoUrl:/ { print db, $2 }' "$values"; }

# download <url> <file>: a new curl for each try, since a host can have an address that doesn't answer (one of
# raw.githubusercontent.com's has been seen to), and a curl's own retries keep to the address it picked.
download() {
  local try rc
  for try in 1 2 3 4 5 6 7 8; do
    curl -fsSL --connect-timeout 5 -m 60 -o "$2" "$1" 2> "$work/curl.log" && return 0
    rc=$?
    [ "$rc" -ne 22 ] || { cat "$work/curl.log" >&2; return "$rc"; }   # an HTTP error, such as 404: no use trying again
    sleep 1
  done
  cat "$work/curl.log" >&2
  return "$rc"
}

# get_release <release> <file>: writes "<database> <version>" for each database in a release of the MOSIP platform.
# The release is a tag (v1.2.1.0) or branch of mosip-infra. Its postgres-init values are in
# deployment/v3/external/postgres/postgres-init/values.yaml, or in init_values.yaml next to that folder in releases
# from before the postgres folder was split (up to v1.2.1.1). Both have the same format.
get_release() {
  local ref="$1" path found=false
  for path in postgres-init/values.yaml init_values.yaml; do
    download "https://raw.githubusercontent.com/mosip/mosip-infra/$ref/deployment/v3/external/postgres/$path" \
      "$work/values.yaml" 2> "$work/get_release.log" && { found=true; break; }
  done
  $found || {
    cat "$work/get_release.log" >&2
    echo "ERROR: could not get the database versions of MOSIP $1. Releases: $(git ls-remote --refs https://github.com/mosip/mosip-infra 'v1.2.*' 'release-1.2.*' |
      sed -nE 's#.*refs/(tags/v|heads/)([0-9.]+|release-.*)$#\2#p' | sort -V | paste -sd' ' -)" >&2
    exit 1
  }
  tr -d "\"'\r" < "$work/values.yaml" |
    awk '/^  [a-z_]+:/ { db = $1; sub(":", "", db) } /^    branch:/ { v = $2; sub(/^v/, "", v); print db, v }' > "$2"
  # New in MOSIP 1.2.1.0. Its upgrade from 1.2.0.1 creates it.
  grep -q '^mosip_otp ' "$2" || echo "mosip_otp 1.2.0.1" >> "$2"
}

csv=""; table=""; failed=false

# add_row <database> <to> <hops> <rollback scripts> <tag> <result> <detail>
add_row() {
  table+="$(printf '%-18s %-10s %-10s %-5s %-8s %-15s %-7s %s' "$1" "$from" "$2" "$3" "$4" "$5" "$6" "$7")"$'\n'
}

# release_tags <repo>: the release versions of a repo (its tags such as v1.2.0, without the v), one per line, cached.
# Fails, and caches nothing, if the tags can't be listed.
release_tags() {
  local file="$work/tags_$(printf '%s' "$1" | tr -c 'A-Za-z0-9' _)"
  if [ ! -f "$file" ]; then
    git ls-remote --tags --refs "$1" > "$file.all" 2> /dev/null || { rm -f "$file.all"; return 1; }
    sed -nE 's|.*refs/tags/v?([0-9]+(\.[0-9]+)+)$|\1|p' "$file.all" | sort -Vu > "$file"; rm -f "$file.all"
  fi
  cat "$file"
}

# fetch <repo> <ref>: fetches db_upgrade_scripts of the repo at the ref, once, and prints where it is
fetch() {
  local dir="$work/$(basename "$1" .git)@$2"
  if [ ! -d "$dir" ]; then   # some databases share a repo and a tag
    { git clone --quiet --depth 1 --no-tags --branch "$2" --no-checkout --filter=blob:none "$1" "$dir" &&
      git -C "$dir" sparse-checkout init --cone && git -C "$dir" sparse-checkout set db_upgrade_scripts &&
      git -C "$dir" checkout --quiet; } 2> "$work/git.log" || { rm -rf "$dir"; return 1; }
  fi
  printf '%s' "$dir"
}

# skipped <a> <b> <repo>: the release versions of the repo between a and b, which the hop from a to b skips
skipped() {
  local a="${1//-/\~}" b="${2//-/\~}" tag
  release_tags "$3" | while read -r tag; do
    [ "$tag" != "$a" ] && [ "$tag" != "$b" ] || continue
    if [ "$(printf '%s\n' "$a" "$tag" "$b" | sort -V | sed -n 2p)" = "$tag" ]; then printf ' v%s' "$tag"; fi
  done
}

list_hops() { # list_hops <database> <repo>
  local db="$1" repo="$2" ref="$scripts_ref" dir sql hops="" version unreachable="" a b route count=0 rollbacks=0 result=OK checks="" tag own db_lines=""
  error() { add_row "$db" - - - "${ref:--}" ERROR "$*"; failed=true; }
  # With -r, the two versions can be given in either order: a rollback goes from the newer one to the older one
  if [ "$action" = rollback ] && [ -n "$to" ] && [ "$from" != "$to" ] &&
    [ "$(printf '%s\n%s\n' "$from" "$to" | tr - '~' | sort -V | head -n 1 | tr '~' -)" = "$from" ]; then
    local older="$from"; from="$to"; to="$older"
  fi
  # The tag that the upgrade job will use: of the newest version in the hops
  if [ -z "$ref" ] && [ "$action" = rollback ]; then ref="v$from"; fi
  if [ -z "$ref" ] && [ -n "$to" ]; then ref="v$to"; fi
  if [ -z "$ref" ]; then
    ref="$(git ls-remote --tags --refs "$repo" 2> /dev/null | sed -nE 's|.*refs/tags/(v?[0-9]+(\.[0-9]+)+)$|\1|p' | sed -E 's/^(v?)(.*)/\2 \1\2/' | sort -V | tail -n 1 | cut -d' ' -f2)" || ref=""
    [ -n "$ref" ] || { error "could not get the release tags of $repo"; return; }
  fi
  dir="$(fetch "$repo" "$ref")" || { error "could not fetch $repo: $(grep -m1 -E '^(fatal|error):' "$work/git.log")"; return; }
  sql="$dir/db_upgrade_scripts/$db/sql"
  [ -d "$sql" ] || { error "no db_upgrade_scripts/$db/sql"; return; }

  # Newest version that can be reached. "~" makes sort put 1.2.0.1-B1 before 1.2.0.1.
  for version in ${to:-$(find "$sql" -name '*_upgrade.sql' | sed -nE 's|.*_to_(.+)_upgrade\.sql$|\1|p' | tr - '~' | sort -rVu | tr '~' -)}; do
    if [ "$version" = "$from" ]; then
      [ -z "$unreachable" ] || { error "no hops from $from to$unreachable"; return; }
      add_row "$db" "$version" 0 - "$ref" "$([ -n "$to" ] && echo SAME || echo LATEST)" "nothing to do"
      return
    fi
    if hops="$(bash "$here/db-hops.sh" "$sql" "$from" "$version" "$action" 2> "$work/hops.log")"; then break; fi
    grep -q "^ERROR: no $action route" "$work/hops.log" || { error "$(tr '\n' ' ' < "$work/hops.log")"; return; }
    unreachable+=" $version"
  done
  [ -n "$hops" ] || { error "no $action hops from $from${to:+ to $to}. Versions with $action scripts: $(find "$sql" -name "*_$action.sql" | sed -E "s|.*/||; s/_${action}\.sql$//; s/_to_/ /" | tr ' ' '\n' | sort -Vu | paste -sd' ' -)"; return; }

  # db-hops.sh gives each hop as its file name has it, in the order to run them. A rollback hop "a b" goes from b to a.
  # The lines are written oldest first, for a rollback too, so that its lines are the upgrade's with the action changed.
  route="$from"
  release_tags "$repo" > /dev/null ||
    checks+="    CHECK: could not list the release tags of $repo, so hops that skip a release were not checked"$'\n'
  while read -r a b; do
    if [ "$action" = upgrade ]; then csv+="$db,$a,$b,$action"$'\n'; else db_lines="$db,$a,$b,$action"$'\n'"${db_lines:-}"; fi
    count=$((count + 1))
    if [ "$action" = upgrade ]; then
      route+=" -> $b"
      if [ -f "$sql/${a}_to_${b}_rollback.sql" ]; then rollbacks=$((rollbacks + 1))
      else checks+="    CHECK: no rollback script for $a to $b"$'\n'; fi
    else
      route+=" -> $a"
    fi
    # A hop that skips a release of the repo which had database changes of its own may leave them out
    for tag in $(skipped "$a" "$b" "$repo"); do
      if own="$(fetch "$repo" "$tag")"; then
        own="$(find "$own/db_upgrade_scripts/$db/sql" -name "*_to_${tag#v}_upgrade.sql" 2> /dev/null | sed 's|.*/||; s/_upgrade\.sql$//' | paste -sd' ' -)"
        [ -z "$own" ] || checks+="    CHECK: the hop from $a to $b skips release $tag, which has its own scripts ($own): check that the hop includes its changes"$'\n'
      else
        checks+="    CHECK: the hop from $a to $b skips release $tag, which could not be fetched: check that it had no database changes"$'\n'
      fi
    done
  done <<< "$hops"
  csv+="$db_lines"
  [ -z "$unreachable" ] || checks+="    CHECK: there are no hops from $version to$unreachable"$'\n'
  if [ "$action" = upgrade ] && [ -z "$to" ] && [[ "$ref" =~ ^v?[0-9] ]] && [ "${ref#v}" != "$version" ]; then
    checks+="    CHECK: the latest release is $ref, but its last hop ends at $version"$'\n'
  fi
  [ -z "$checks" ] || result=CHECK
  if [ "$action" = upgrade ]; then rollbacks="$rollbacks/$count"; else rollbacks=-; fi
  add_row "$db" "$version" "$count" "$rollbacks" "$ref" "$result" "$route"
  table+="$checks"
}

if [ "$database" = all ]; then
  get_release "$from_release" "$work/from"
  if [ -n "$to_release" ]; then get_release "$to_release" "$work/to"; fi
fi

found=false
while read -r db repo <&3; do
  # mosip_toolkit is left out of "all" for now: it has no upgrade script from its version in MOSIP 1.2.0.1
  if [ "$database" = all ]; then
    [ "$db" != mosip_toolkit ] || continue
    from="$(awk -v db="$db" '$1 == db { print $2 }' "$work/from")"
    if [ -n "$to_release" ]; then to="$(awk -v db="$db" '$1 == db { print $2 }' "$work/to")"; fi
    if [ -z "$from" ] || { [ -n "$to_release" ] && [ -z "$to" ]; }; then
      from="${from:--}"; add_row "$db" "${to:--}" - - - ERROR "not in both MOSIP releases"; failed=true; found=true
      continue
    fi
    if ! [[ "$from" =~ ^[0-9] ]] || ! [[ "${to:-0}" =~ ^[0-9] ]]; then
      add_row "$db" "${to:--}" - - - ERROR "mosip-infra gives a branch, not a version, for it"; failed=true; found=true
      continue
    fi
  elif [ "$database" != "$db" ]; then continue; fi
  found=true
  echo "Checking $db ..." >&2
  list_hops "$db" "$repo"
done 3<<< "$(repos)"
[ "$found" = true ] || { echo "ERROR: no such database: $database. Databases: $(repos | cut -d' ' -f1 | paste -sd' ' -)" >&2; exit 1; }

echo >&2
[ -n "$output" ] || printf '%s' "$csv"
{
  printf '\n%-18s %-10s %-10s %-5s %-8s %-15s %-7s %s\n' DATABASE FROM TO HOPS ROLLBACK TAG RESULT DETAIL
  printf '%s' "$table"
} >&2
[ "$failed" = false ] || { [ -z "$output" ] || echo "ERROR: $output was not written, as some databases have an ERROR" >&2; exit 1; }
if [ -n "$output" ]; then
  [ -n "$csv" ] || { echo "Nothing to $action: $output was not written" >&2; exit 0; }
  printf '%s' "$csv" > "$output"
  echo "Wrote $(printf '%s' "$csv" | wc -l) hops to $output. Check any CHECK above, and remove the hops of databases that you don't want to $action." >&2
fi
