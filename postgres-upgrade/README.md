# Postgres Upgrade

## Overview
* Upgrades (or rolls back) the schema and data of one MOSIP database from one version to another.
* The image contains no service scripts. When it runs, it fetches `db_upgrade_scripts/<database>` from the given git repo, so network access to the repo is needed. It uses the tag of the newest version in the hops (such as `v1.3.1`), or `GIT_BRANCH` if that is set.
* Give it an `upgrade.csv` that lists the hops, one per line: `<database>,<from>,<to>,<upgrade|rollback>`. Each stands for the file `sql/<from>_to_<to>_<action>.sql`. A database's lines are listed oldest first, for a rollback too. Lines for other databases are ignored.
* Before the database is touched, it checks that each hop starts where the one before it ended, and that all the SQL files exist. Then it runs the hops: an upgrade from the first line down, and a rollback from the last line up. The run stops at the first hop that fails.

## Install

### Docker
* Make sure docker is installed and the user has the necessary privileges to run docker commands.
* Set `SU_USER_PWD` (superuser password) and `DB_USER_PWD` (password for any DB user that the upgrade creates) in your shell, and run:
```sh
docker run --rm \
  -e GIT_REPO_URL=https://github.com/mosip/admin-services.git \
  -e DB_SCRIPTS_DIR=mosip_master \
  -e UPGRADE_CSV="$(cat upgrade.csv)" \
  -e DB_SERVERIP=<db host> \
  -e DB_PORT=5432 \
  -e SU_USER=postgres \
  -e SU_USER_PWD \
  -e DB_USER_PWD \
  -e DBUSER_PWD="$DB_USER_PWD" \
  -e PRIMARY_LANGUAGE_CODE=eng \
  mosipdev/postgres-upgrade:develop
```
* To check and list the hops without running them, add `-e PLAN_ONLY=true`. No DB settings are needed.
* To roll back, use the same lines as for the upgrade, with `rollback` as the action. They are run from the last line up. For example, to go from 1.3.1 back to 1.2.0.2:
  ```
  mosip_kernel,1.2.0.2,1.3.0,rollback
  mosip_kernel,1.3.0,1.3.1,rollback
  ```

### K8 cluster
Use the [helm chart](../helm/postgres-upgrade) or the [deploy scripts](../deploy/postgres-upgrade).

## List the hops
To list the hops from a version to the latest release, as lines for `upgrade.csv`:
```sh
./list-hops.sh -t 1.2.0.1 mosip_master                 # one DB, to the latest release of its repo
./list-hops.sh -t 1.2.0.1 mosip_master -t 1.3.0        # one DB, to a given version
./list-hops.sh -t 1.2.0.1 mosip_master -b develop      # one DB, to the newest version in a branch of its repo
./list-hops.sh -t 1.2.1.0 all -t 1.2.1.1               # every DB, from MOSIP 1.2.1.0 to 1.2.1.1
./list-hops.sh -t 1.2.1.0 all -b release-1.2.2.x        # every DB, from MOSIP 1.2.1.0 to the versions on a mosip-infra branch
./list-hops.sh -b release-1.2.2.x all                  # every DB, from the versions on a mosip-infra branch to the latest
./list-hops.sh -o ../deploy/postgres-upgrade/upgrade.csv -t 1.2.1.0 all -t 1.2.1.1   # written to the file, only if no DB has an ERROR
```
To list the rollback hops, add `-r` and give both versions, older first, as in `upgrade.csv` and the SQL file names (the other order works too). It rolls back from the newer one to the older one, and reads the scripts from the newer one's tag. The lines are the upgrade's, with `rollback` as the action:
```sh
./list-hops.sh -r -t 1.2.0.2 mosip_kernel -t 1.3.1
./list-hops.sh -r -o rollback.csv -t 1.2.1.0 all -t 1.2.1.1
```
The `-t` or `-b` before the database (or `all`) is where to start from, and the one after it where to go to. With a database name, the tags are versions of that database. With `all`, they are tags or branches of mosip-infra, releases of the MOSIP platform: in MOSIP 1.2.1.0, for example, `mosip_kernel` is at 1.3.0. If a database has taken a modular release since, remove the hops that it is already past.

The lines are followed by a table of the results. Resolve any `CHECK` or `ERROR` in it.
