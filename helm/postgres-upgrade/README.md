# Postgres Upgrade

Runs one Job for each database listed in `upgrade.csv`, which fetches the database's upgrade scripts from git and runs them. A Job runs for a database only if it is enabled **and** has lines in `upgrade.csv`:

| `databases.<database>.enabled` | Lines in `upgrade.csv` | Result |
|---|---|---|
| `true` | yes | A Job runs its hops |
| `true` | no | Skipped: no Job, the database is not touched |
| `false` | yes | Skipped: its lines are ignored |

`enabled` defaults to `true`, except for `mosip_toolkit`, whose upgrades are not supported yet. A database is skipped without any message, so check that the plan step lists a Job for every database you expect. A line in `upgrade.csv` for a database that isn't under `databases` fails the install, so that a misspelt name isn't ignored.

* Make sure Postgres server(s) are running, and take a backup.
* Plan a maintenance window, and scale down the services that use the databases. Each service's `upgrade.sh` ends all connections to its database before each hop, and every database's Job starts at the same time.
* The Jobs clone the upgrade scripts from git, so the cluster must be able to reach GitHub, or the repos set as `databases.<database>.repoUrl`. In a cluster without internet access, point `repoUrl` at an internal mirror that has the same tags.
* Make sure these Secrets exist in the namespace. Both names can be changed under `databaseDefaults`.
  * `postgres-postgresql`: superuser password
  * `db-common-secrets`: password for DB users, created by the `postgres-init` chart
* List the hops in `upgrade.csv`, one per line, oldest first. For an upgrade, the first hop of each database must start at the version it is at now. For a rollback, use the same lines with `rollback` as the action: they are run from the last line up, and the last line must end at the version it is at now. See [upgrade.csv](../../deploy/postgres-upgrade/upgrade.csv) for an example.
  ```
  mosip_keymgr,1.3.0,1.4.0,upgrade
  mosip_keymgr,1.4.0,1.4.1,upgrade
  ```
* Prepare and check `upgrade.csv` with `list-hops.sh`, as described [here](../../deploy/postgres-upgrade/README.md#prepare-upgradecsv).
* The scripts are fetched from the repo set under `databases` in `values.yaml`, at the tag of the newest version in the database's hops (`v1.4.1` above). If there is no such tag, set `databases.<database>.branch`.
* Add mosip helm repo
  ```
  $ helm repo add mosip https://mosip.github.io/mosip-helm
  ```
* Check the hops, without touching the databases. Use a release name of its own: in the `postgres-upgrade` release, switching `planOnly` on and off again would repeat upgrades that are already done. The check's Jobs and ConfigMaps are named `db-<database>-plan-<hash>`, an upgrade's `db-<database>-upgrade-<hash>`, and a rollback's `db-<database>-rollback-<hash>`. The hash comes from the database's settings and its lines in `upgrade.csv`.
  ```
  $ helm -n postgres upgrade --install postgres-upgrade-plan mosip/postgres-upgrade -f <your values file> --set-file upgradeCsv=upgrade.csv --set planOnly=true --set-string planRun=$(date +%s) --wait --wait-for-jobs --timeout 10m
  $ kubectl -n postgres logs -l app.kubernetes.io/instance=postgres-upgrade-plan --prefix --tail=-1 --max-log-requests 20
  ```
* Run the helm chart
  ```
  $ helm -n postgres upgrade --install postgres-upgrade mosip/postgres-upgrade -f <your values file> --set-file upgradeCsv=upgrade.csv
  ```
* Once a database is upgraded, remove its lines from `upgrade.csv`, so that a later run can't repeat its upgrade.

## Security and limits
* The Jobs run as user 1001, not root, with all capabilities dropped, the `RuntimeDefault` seccomp profile and a read-only root filesystem. The scripts are cloned into `/tmp`, an `emptyDir`. No ServiceAccount token is mounted, as the Jobs don't use the Kubernetes API.
* Passwords come only from the Secrets.
* `activeDeadlineSeconds` stops a Job that runs longer than that, so that it doesn't keep running after Helm stops waiting. `deploy/postgres-upgrade/postgres-upgrade.sh` sets it to match Helm's `--timeout`. It is unset by default. Stopping the Job ends `psql`, but **Postgres may go on running the statement it was in, and keep its locks**, until it notices the client is gone. Before running the database again, check that nothing of the Job is still running on it, and cancel it if needed:
  ```
  SELECT pid, state, now() - query_start AS running_for, left(query, 80) FROM pg_stat_activity WHERE datname = '<database>';
  SELECT pg_cancel_backend(<pid>);
  ```

## Running hops again
Nothing checks the version a database is actually at: a hop runs whatever its SQL file says, and **a hop that is run twice can damage the database.** The chart only avoids running a database again when nothing about it has changed. A database's Job runs its lines again when:
* its lines in `upgrade.csv` change;
* its `attempt` changes;
* any of its settings change, including those under `databaseDefaults`, such as `host`, `port`, `primaryLanguageCode` or the Secret names. A change there runs every database's lines again.

So once a database's hops are done, remove its lines from `upgrade.csv` before running the chart again, and check the plan release's output before each real run.

## If an upgrade fails
The Job's log says which hop failed. Check the database, since that hop may be partly applied. Then remove the hops that are done from `upgrade.csv` and run the chart again. If the first hop failed, or the Job was stopped by `activeDeadlineSeconds` (check for a statement still running first, see [Security and limits](#security-and-limits)), there may be nothing to remove, so change `attempt` of that database instead (for example to `2`). Databases whose settings and lines haven't changed are not run again.

A Job can't be changed once it is created. So if you change `image`, `resources`, `nodeSelector`, `tolerations` or the security contexts and run the chart again while a database that is done still has its lines in `upgrade.csv`, Helm fails with `spec.template: field is immutable` for that database. The Jobs of databases with new lines may already have been created, so check them. Remove the lines of the databases that are done, as above, and run it again. A new image doesn't make finished Jobs run again, as that would repeat hops that are done.

## Migrating from the earlier chart
`upgrade.csv` has the same format as before, but is passed with `--set-file` instead of as a ConfigMap that you create. The `database:` values are no longer used:

| Before | Now |
|---|---|
| `database.host`, `database.port` | `databaseDefaults.host`, `databaseDefaults.port` |
| `database.plangcode` | `databaseDefaults.primaryLanguageCode` |
| `database.su.su_password` | Secret named in `databaseDefaults.su.secret` |
| `database.dbu.dbu_password` | Secret named in `databaseDefaults.dbUser.secret` |
