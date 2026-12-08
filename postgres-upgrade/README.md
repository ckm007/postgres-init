# Postgres Upgrade

## Overview
* Upgrades (or rolls back) the schema and data of one MOSIP database from one version to another.
* The image contains no service scripts. When it runs, it fetches `db_upgrade_scripts/<database>` from the given git repo and branch, so network access to the repo is needed.
* Give it the current and target versions. `db-hops.sh` works out the hops in between from the names of the SQL files, `sql/<from>_to_<to>_<action>.sql`. If there is more than one route, it uses the one with the most hops.
* The hops are worked out and listed before the database is touched, and then run in order. The run stops at the first hop that fails.

## Install

### Docker
* Make sure docker is installed and the user has the necessary privileges to run docker commands.
* Set `SU_USER_PWD` (superuser password) and `DB_USER_PWD` (password for any DB user that the upgrade creates) in your shell, and run:
```sh
docker run --rm \
  -e GIT_REPO_URL=https://github.com/mosip/admin-services.git \
  -e GIT_BRANCH=develop \
  -e DB_SCRIPTS_DIR=mosip_master \
  -e DB_CURRENT_VERSION=1.2.0.1 \
  -e DB_TARGET_VERSION=1.3.0 \
  -e DB_SERVERIP=<db host> \
  -e DB_PORT=5432 \
  -e SU_USER=postgres \
  -e SU_USER_PWD \
  -e DB_USER_PWD \
  -e DBUSER_PWD="$DB_USER_PWD" \
  -e PRIMARY_LANGUAGE_CODE=eng \
  mosipdev/postgres-upgrade:develop
```
* To list the hops without running them, add `-e PLAN_ONLY=true`. No DB settings are needed.
* To roll back, add `-e ACTION=rollback`, with the older version as `DB_TARGET_VERSION`.

### K8 cluster
Use the [helm chart](../helm/postgres-upgrade) or the [deploy scripts](../deploy#db-upgrade).
