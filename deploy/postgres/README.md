# Postgres

Installs Postgres in the cluster, with an Istio gateway to reach it. To use a Postgres outside the cluster instead, see [Using an external Postgres](#using-an-external-postgres).

| File | What it is |
|---|---|
| `postgres-install.sh` | Installs Postgres and its gateway |
| `postgres-delete.sh` | Deletes them, and Postgres's PVC |
| `values.yaml` | Postgres values |
| `istio-addons-values.yaml` | Gateway values, such as its host and port |
| `nginx/` | For an Nginx Ingress gateway instead of Istio |
| `ansible/` | Installs Postgres on a VM instead |

## Install
```sh
./postgres-install.sh
```
* A random password will get assigned for `postgres` user if you have not specified a password. The password may be obtained from Rancher console.
* Set these, if needed, in front of the command: `NS` (the namespace, default `postgres`), `VALUES` and `ISTIO_VALUES` (default: the files in this folder).

## Test
* Make sure docker is running from machine you are testing.
* Postgres is accessible over "internal" channel, i.e. over Wireguard.  Make sure you have the Wireguard setup along with credentials to connect to internal load balancer.
* Connect to postgres:
```sh
docker run -it --rm postgres psql -h <hostname pointing to load balancer> -U postgres -p 5432
```

## Delete
Note that PVC and PV are not deleted after helm delete.  So if you would like to postgres again, make sure you delete PVC and PV.
```sh
./postgres-delete.sh
```

## Using an external Postgres
For a Postgres server outside the cluster, such as Amazon RDS, Azure Database for PostgreSQL, Google Cloud SQL or a VM. The init and upgrade steps work against any Postgres 16 server that the cluster can reach.

1. **Skip `postgres-install.sh`**: it installs Postgres in the cluster.
2. **Create the namespace and the `postgres-postgresql` Secret yourself**, with the password of the server's admin user, with [`generate-secret.py`](../postgres-init/README.md#db-commons-secret-and-postgres-postgresql-secret-creation). `db-common-secrets` is created by `postgres-init` as usual.
3. **In [`postgres-init/values.yaml`](../postgres-init/values.yaml)**, set `host`, `port` and `su.user` of each DB to the server and its admin user.
4. **In [`postgres-upgrade/values.yaml`](../postgres-upgrade/values.yaml)**, set `databaseDefaults.host`, `port` and `su.user` the same way, or per DB under `databases.<db>`.
5. **Run** `postgres-init/postgres-init.sh` and `postgres-upgrade/postgres-upgrade.sh` with `NS=<namespace>`, as usual.

Notes:
* **The admin user of a managed service is not a real superuser** (`rds_superuser` on RDS, `azure_pg_admin` on Azure). Some init or upgrade SQL may fail with it, such as changing an object's owner or creating an extension. Run the check-only step first, and test the upgrade on a copy of the DB.
* **Network:** the Jobs run without an Istio sidecar, so mesh egress rules don't apply to them. A Kubernetes NetworkPolicy, and the server's firewall or security group, must allow the cluster to reach the DB host and port.
* **TLS:** the Jobs' `psql` uses its default, `sslmode=prefer`: it uses TLS when the server offers it, so a server that requires TLS works, but it doesn't check the server's certificate. Checking it (`sslmode=verify-full` with a CA) is not supported yet.

## DB export

* Export all DB's to a single file via below command:
  ```
  pg_dumpall -c --if-exists -h <HOSTNAME> -p <PORT-NUMBER> -U <USERNAME> -f <BACKUP_FILE_NAME>.dump
  ```

## DB import

* Import DB's from backup file via below command:
  ```
  psql -h <HOSTNAME> -p <PORT-NUMBER> -U <USERNAME> -f <BACKUP_FILE_NAME>.dump
  ```

## Troubleshooting
* If you face login issues even when the password entered is correct, it could be due to previous PVC, and PV.  Delete them, but exercise caution as this will delete all persistent data.
* If you face below error while importing db's.
  ```
  psql:all-db-backup.dump:139: ERROR:  option "locale" not recognized                                             
  LINE 1: ...late1 WITH TEMPLATE = template0 ENCODING = 'UTF8' LOCALE = '...
  ```
  Then replace `LOCALE` with `LC_COLLATE` in `<BACKUP_FILE_NAME>.dump` file via sed command.
  ```
  sed -i 's/LOCALE/LC_COLLATE/g' <BACKUP_FILE_NAME>.dump
