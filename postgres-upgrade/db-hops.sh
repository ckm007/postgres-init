#!/usr/bin/env bash
# Works out the hops that take a database from one version to another, from the SQL files available.
## Usage: ./db-hops.sh <sql dir> <current version> <target version> [upgrade|rollback]
#
# Prints one hop per line, in the order to run them: "<from> <to>", which stands for the file
# <from>_to_<to>_<action>.sql. A rollback hop therefore takes the database from <to> back to <from>.
#
# Where there is more than one route, the one with the most hops is used: a file that skips versions
# may leave out what the versions in between do.

set -euo pipefail

die() { echo "ERROR: $*" >&2; exit 1; }

[ $# -ge 3 ] || die "usage: $0 <sql dir> <current version> <target version> [upgrade|rollback]"
sql_dir="$1"; current="$2"; target="$3"; action="${4:-upgrade}"
case "$action" in upgrade|rollback) ;; *) die "action must be 'upgrade' or 'rollback', not '$action'" ;; esac
[ "$current" != "$target" ] || die "the database is already at $target"

# next[v]: versions that can be reached from v in one hop
declare -A next
for file in "$sql_dir"/*_to_*_"$action".sql; do
  [ -f "$file" ] || continue
  name="$(basename "$file" "_$action.sql")"
  from="${name%%_to_*}"; to="${name#*_to_}"
  if [ "$action" = upgrade ]; then next[$from]+=" $to"; else next[$to]+=" $from"; fi
done

best=""; best_count=0; tied=""
# find_routes <version> <route so far, as " v1 v2 ... "> <number of hops so far>
find_routes() {
  local version="$1" route="$2" count="$3" n
  if [ "$version" = "$target" ]; then
    if [ "$count" -gt "$best_count" ]; then best="$route"; best_count="$count"; tied=""
    elif [ "$count" -eq "$best_count" ]; then tied="$route"; fi
    return
  fi
  for n in ${next[$version]:-}; do
    case "$route" in *" $n "*) continue ;; esac
    find_routes "$n" "$route$n " $((count + 1))
  done
}
find_routes "$current" " $current " 0

[ -n "$best" ] || die "no $action route from $current to $target. Available hops:
$(for v in "${!next[@]}"; do for n in ${next[$v]}; do echo "  $v to $n"; done; done | sort -V)"
[ -z "$tied" ] || die "two $action routes from $current to $target are equally long:
 $best
 $tied"

read -ra versions <<< "$best"
for ((i = 1; i < ${#versions[@]}; i++)); do
  if [ "$action" = upgrade ]; then echo "${versions[i-1]} ${versions[i]}"; else echo "${versions[i]} ${versions[i-1]}"; fi
done
