# Postgres Upgrade

Runs one Job per enabled database, which fetches the database's upgrade scripts from git and runs them.

* Make sure Postgres server(s) are running, and take a backup.
* Make sure these Secrets exist in the namespace. Both names can be changed under `databaseDefaults`.
  * `postgres-postgresql`: superuser password
  * `db-common-secrets`: password for DB users, created by the `postgres-init` chart
* In your values file, enable each database to upgrade, and set `currentVersion` to the version it is at now and `targetVersion` to the version to take it to. The hops in between are worked out automatically. See `values.yaml` for all settings.
  ```yaml
  databases:
    mosip_master:
      enabled: true
      currentVersion: "1.2.0.1"
      targetVersion: "1.3.0"
  ```
* Add mosip helm repo
  ```
  $ helm repo add mosip https://mosip.github.io/mosip-helm
  ```
* Run the helm chart
  ```
  $ helm -n postgres upgrade --install postgres-upgrade mosip/postgres-upgrade -f <your values file>
  ```
* Once a database is upgraded, disable it again, so that a later run can't repeat its upgrade.

## If an upgrade fails
The Job's log says which hop failed. Check the database, since that hop may be partly applied. Then set `currentVersion` to the version the database is at and run the chart again. If `currentVersion` doesn't change, change `attempt` instead (for example to `2`). Databases whose settings haven't changed are not run again.

## Migrating from the CSV-based chart
The `database:` values and `upgrade.csv` are no longer used:

| Before | Now |
|---|---|
| `upgrade.csv` rows | `databases.<db>.currentVersion` and `targetVersion` |
| `database.host`, `database.port` | `databaseDefaults.host`, `databaseDefaults.port` |
| `database.plangcode` | `databaseDefaults.primaryLanguageCode` |
| `database.su.su_password` | Secret named in `databaseDefaults.su.secret` |
| `database.dbu.dbu_password` | Secret named in `databaseDefaults.dbUser.secret` |
