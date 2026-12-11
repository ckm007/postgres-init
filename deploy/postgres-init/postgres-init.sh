#!/bin/bash
# Script to initialize the DB. 
## Usage: ./postgres-init.sh [kubeconfig]
##   NS=postgres-test ./postgres-init.sh           the namespace of Postgres (default: postgres)
##   VALUES=my-values.yaml ./postgres-init.sh      the values file (default: values.yaml next to this script)

if [ $# -ge 1 ] ; then
  export KUBECONFIG=$1
fi

here="$(cd "$(dirname "$0")" && pwd)"   # the default values file is next to this script, wherever it is run from

function initialize_db() {
  NS="${NS:-postgres}"
  VALUES="${VALUES:-$here/values.yaml}"
  CHART_VERSION=0.0.1-develop
  helm repo update
  while true; do
      read -p "CAUTION: all existing data in namespace $NS will be lost. Are you sure?(Y/n)" yn
      if [ $yn = "Y" ]
        then
          echo Removing any existing installation
          helm -n $NS delete postgres-init || true
          echo Initializing DB
          helm -n $NS install postgres-init mosip/postgres-init -f "$VALUES" --version $CHART_VERSION --wait --wait-for-jobs
          break
        else
          break
      fi
  done
  return 0
}

# set commands for error handling.
set -e
set -o errexit   ## set -e : exit the script if any statement returns a non-true return value
set -o nounset   ## set -u : exit the script if you try to use an uninitialised variable
set -o errtrace  # trace ERR through 'time command' and other functions
set -o pipefail  # trace ERR through pipes
initialize_db   # calling function
