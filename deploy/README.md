# Deployment scripts

Scripts and values to install Postgres in a cluster, create the MOSIP DBs, upgrade them, and load master data. Each folder has a README.

| Folder | What it does | Run |
|---|---|---|
| [postgres](postgres/README.md) | Installs Postgres in the cluster, or [use an external one](postgres/README.md#using-an-external-postgres) | `postgres/postgres-install.sh` |
| [postgres-init](postgres-init/README.md) | Creates the MOSIP DBs, users and roles | `postgres-init/postgres-init.sh` |
| [postgres-upgrade](postgres-upgrade/README.md) | Upgrades or rolls back the DBs from one MOSIP version to another | `postgres-upgrade/postgres-upgrade.sh` |
| [masterdata-loader](masterdata-loader/README.md) | Loads master data into `mosip_master` | `masterdata-loader/install.sh` |

In order, for a new install: `postgres`, then `postgres-init`, then `masterdata-loader`. For an upgrade: `postgres-upgrade`.

The scripts can be run from any folder: their default values files are the ones next to them. Each takes the namespace as `NS` (default `postgres`) and a kubeconfig as its first argument, for example:
```sh
NS=postgres ./postgres-init/postgres-init.sh
```
The MOSIP services read the DB Secrets and the `postgres-setup-config` ConfigMap from the `postgres` namespace, through the copy scripts in [mosip-infra](https://github.com/mosip/mosip-infra/tree/develop/deployment/v3). Use another `NS` only for a Postgres of its own, such as one to test an upgrade.
