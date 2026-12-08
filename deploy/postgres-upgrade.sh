#!/bin/bash
# Upgrades the DBs enabled in postgres-upgrade-values.yaml.
## Usage: ./postgres-upgrade.sh [kubeconfig]

if [ $# -ge 1 ] ; then
  export KUBECONFIG=$1
fi

function upgrade_db() {
  NS=postgres
  CHART_VERSION=0.0.1-develop
  helm repo add mosip https://mosip.github.io/mosip-helm
  helm repo update
  read -p "CAUTION: take a DB backup first. Is postgres-upgrade-values.yaml set correctly, with only the DBs to upgrade enabled?(Y/n) " yn
  if [ "$yn" = "Y" ]
    then
      echo Upgrading DB
      helm -n $NS upgrade --install postgres-upgrade mosip/postgres-upgrade -f postgres-upgrade-values.yaml --version $CHART_VERSION --wait --wait-for-jobs --timeout 60m
  fi
  return 0
}

# set commands for error handling.
set -e
set -o errexit   ## set -e : exit the script if any statement returns a non-true return value
set -o nounset   ## set -u : exit the script if you try to use an uninitialised variable
set -o errtrace  # trace ERR through 'time command' and other functions
set -o pipefail  # trace ERR through pipes
upgrade_db   # calling function
