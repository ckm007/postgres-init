# Local test of postgres-upgrade

Tests the `postgres-upgrade` Docker image on your machine, with no Kubernetes. The steps below:
1. set up the MOSIP databases at the versions of one MOSIP release, in a local Postgres;
2. upgrade them to the next release, using the image built from this repo;
3. roll them back;
4. delete everything.

The upgrade from MOSIP 1.2.1.0 to 1.2.1.1 has been tested this way: [`deploy/postgres-upgrade/upgrade.csv`](../../deploy/postgres-upgrade/upgrade.csv) is the file it used.

| Script | What it does |
|---|---|
| `mosip-postgres-setup.sh` | Creates the Docker network `mosip-net` and the Postgres 16 container `mosip-postgres`, and creates the 15 MOSIP databases with `mosipid/postgres-init:1.3.0`, at their MOSIP 1.2.1.0 versions |
| `../list-hops.sh` | Lists the hops between two MOSIP releases and writes them to a CSV file |
| `mosip-postgres-upgrade.sh` | Builds the image from `..`, runs it for each database in the CSV file, and summarises the logs |
| `mosip-postgres-delete.sh` | Removes the container, its data volume, the network and the logs |

The CSV files made here are not committed (see `.gitignore`).

## Prerequisites
The upgrade itself runs in the `postgres-upgrade` image, which brings its own `bash`, `git` and `psql` (Postgres 16 client). So the machine running the test needs only what the scripts here and `list-hops.sh` use:

| Needed | For |
|---|---|
| Linux, or macOS with bash 4+ first on the `PATH` (for example from Homebrew; the bash 3.2 that ships with macOS lacks `declare -A`) | All the scripts |
| Docker. The scripts use `sudo docker` if `docker` alone doesn't work, and ask for the `sudo` password at the start. | Postgres 16, `postgres-init` and the upgrade image |
| `git` 2.25 or later, and `curl` | `list-hops.sh`: release tags and scripts from GitHub, and the release versions from mosip-infra |
| `python3` with PyYAML | Reading the charts' `values.yaml` |
| Access to GitHub, raw.githubusercontent.com and Docker Hub | Scripts are fetched when they run; images are pulled, and the image build installs packages |
| Port 5432 free, or set `PG_PORT` | The local Postgres |

Run everything from this directory:
```sh
cd postgres-upgrade/test
```

## 1. Set up the databases at MOSIP 1.2.1.0
```sh
./mosip-postgres-setup.sh
```
It creates the network and Postgres, then creates each database from its repo's tag: `v1.3.0` for most, and `v1.2.2.2` for `mosip_pms`, as in `init_values.yaml` of mosip-infra v1.2.1.0.

Check that the summary says `initialised: 15   skipped: 0   failed: 0`, and that no log has SQL errors. The logs are in `/tmp/mosip-db-init-logs`.

* `FORCE=1` recreates databases that already exist: use it to start the test again from clean 1.2.1.0 databases.
* `ONLY="mosip_master mosip_ida"` sets up only those databases.
* `SU_PWD` and `DBUSER_PWD` set the passwords (default `mosip@123`). Use the same values for every script.

## 2. List the upgrade hops
```sh
../list-hops.sh -t 1.2.1.0 all -t 1.2.1.1
```
This only prints. Check the table:
* Every database is `OK`, or `SAME` when it has nothing to do. Resolve any `CHECK` or `ERROR` before going on.
* `FROM` is the version that step 1 created, and `TO` the version in MOSIP 1.2.1.1.

The start release must be the one that step 1 set up: the first hop of each database must start at the version it is at.

Then write the file:
```sh
../list-hops.sh -o upgrade.csv -t 1.2.1.0 all -t 1.2.1.1
cat upgrade.csv
```
It has 13 hops, for 11 databases. `mosip_prereg`, `mosip_resident`, `mosip_otp` and `mosip_digitalcard` are at the same version in both releases, so they have none.

## 3. Check the upgrade without running it
```sh
PLAN_ONLY=1 ./mosip-postgres-upgrade.sh
```
For each database, the image checks the lines of `upgrade.csv`, fetches its scripts from the tag of its newest version, and checks that every SQL file is there. The databases are not touched. Every database must be `PASS`.

## 4. Upgrade
```sh
./mosip-postgres-upgrade.sh
```
The summary shows, for each database:
* `PASS`, with the hops it ran, such as `1.3.0 -> 1.4.0 -> 1.4.1`, and how many hops had no SQL to run (their file only prints "Upgrade Queries not required");
* `WARN` if a hop has no rollback script;
* `FAIL` if the image failed or a log has an SQL error, with the first errors.

The logs are in `/tmp/mosip-db-upgrade-logs/upgrade_<database>.log`. Each ends with `<database> is now at <version>`.

Result for 1.2.1.0 to 1.2.1.1: all 11 databases `PASS`. Only three hops run SQL: `mosip_credential` (3 indexes), `mosip_idmap` (2) and `mosip_regprc` (1). The other hop files have nothing to run.

## 5. Roll back
List the rollback hops, with `-r`, the older release first as in the CSV files and the SQL file names:
```sh
../list-hops.sh -r -t 1.2.1.0 all -t 1.2.1.1
../list-hops.sh -r -o rollback.csv -t 1.2.1.0 all -t 1.2.1.1
cat rollback.csv
```
`rollback.csv` has the same lines as `upgrade.csv`, with `rollback` as the action. The image runs them from the last line up, so each database goes back from its newest version, one hop at a time.

Check, then roll back:
```sh
PLAN_ONLY=1 CSV=rollback.csv ./mosip-postgres-upgrade.sh
CSV=rollback.csv ./mosip-postgres-upgrade.sh
```
The logs are in `/tmp/mosip-db-upgrade-logs/rollback_<database>.log`.

Result for 1.2.1.1 back to 1.2.1.0: all 11 databases `PASS`. The rollback drops the indexes that the upgrade created: 3 in `mosip_credential`, 2 in `mosip_idmap` and 1 in `mosip_regprc`.

To repeat the upgrade after the rollback, run step 4 again.

## 6. Delete everything
```sh
./mosip-postgres-delete.sh
```
It shows what it will remove and asks you to type `yes`:
* the `mosip-postgres` container, and any other container on the network, such as a stopped upgrade;
* the data volume `mosip-pgdata`, with all the databases;
* the `mosip-net` network;
* the logs in `/tmp/mosip-db-init-logs`.

`YES=1` skips the question. `KEEP_DATA=1` keeps the volume and `KEEP_NETWORK=1` the network. `PRUNE_IMAGES=1` also removes the Postgres and postgres-init images. `ONLY_DBS="mosip_ida"` only drops those databases.

The upgrade logs in `/tmp/mosip-db-upgrade-logs` are kept; remove them with `rm -rf /tmp/mosip-db-upgrade-logs`. The image `mosip-postgres-upgrade:local` is kept too; remove it with `docker rmi mosip-postgres-upgrade:local`.

## Options of mosip-postgres-upgrade.sh
| Setting | Use |
|---|---|
| `PLAN_ONLY=1` | Check only: the databases are not touched |
| `CSV=rollback.csv` | Another CSV file. Default: `upgrade.csv` here |
| `ONLY="mosip_master mosip_ida"` | Only these databases |
| `BRANCHES="mosip_keymgr=release-1.4.x"` | Fetch a database's scripts from this branch, not from the tag of its newest version |
| `IMAGE=mosipdev/postgres-upgrade:develop BUILD=0` | Test a published image instead of building one |
| `LOG_DIR` | Where the logs go. Default: `/tmp/mosip-db-upgrade-logs` |

A database with `enabled: false` in the chart's [values.yaml](../../helm/postgres-upgrade/values.yaml), such as `mosip_toolkit`, is skipped, as in the chart.

## If something fails
* **A database fails during the upgrade or rollback:** read its log. Fix the cause, remove the lines of the hops that are done from the CSV (for a rollback, the last lines), and run it again for that database, with the same CSV:
  * upgrade: `ONLY="<database>" ./mosip-postgres-upgrade.sh`
  * rollback: `CSV=rollback.csv ONLY="<database>" ./mosip-postgres-upgrade.sh`

  Or start again from clean databases with `FORCE=1 ./mosip-postgres-setup.sh`.
* **`list-hops.sh` can't download from raw.githubusercontent.com:** it tries 8 times, each with a new connection, as one of GitHub's addresses has been seen not to answer. Run it again if it still fails.
* **Ctrl-C** stops the whole run and removes the running upgrade container.
* **Postgres doesn't start:** check that port 5432 is free, or set `PG_PORT`.
