#!/bin/bash
# Installs postgres inside the cluster
## Usage: ./postgres-install.sh [kubeconfig]
##   NS=postgres-test ./postgres-install.sh                     the namespace to install in (default: postgres)
##   VALUES=my-postgres-values.yaml ./postgres-install.sh       Postgres values (default: postgres-values.yaml)
##   ISTIO_VALUES=my-istio-values.yaml ./postgres-install.sh    gateway values, such as its host and port
##                                                              (default: postgres-istio-addons-values.yaml)

if [ $# -ge 1 ] ; then
  export KUBECONFIG=$1
fi

NS="${NS:-postgres}"
VALUES="${VALUES:-postgres-values.yaml}"
ISTIO_VALUES="${ISTIO_VALUES:-postgres-istio-addons-values.yaml}"
ISTIO_ADDONS_CHART_VERSION=1.0.0

helm repo add bitnami https://charts.bitnami.com/bitnami
helm repo add mosip https://mosip.github.io/mosip-helm
helm repo update
echo Create $NS namespace
kubectl create namespace $NS
kubectl label ns $NS istio-injection=enabled --overwrite

function installing_postgres() {
  echo Installing  Postgres
  helm -n $NS install postgres bitnami/postgresql \
  --set image.repository="mosipid/postgresql" \
  --set image.tag="16.0.0-debian-11-r13" \
  --version 13.1.5 -f "$VALUES" --wait
  echo Installed Postgres
  echo Installing gateways and virtual services
  helm -n $NS install istio-addons mosip/istio-addons --version $ISTIO_ADDONS_CHART_VERSION -f "$ISTIO_VALUES" --wait
  return 0
}

# set commands for error handling.
set -e
set -o errexit   ## set -e : exit the script if any statement returns a non-true return value
set -o nounset   ## set -u : exit the script if you try to use an uninitialised variable
set -o errtrace  # trace ERR through 'time command' and other functions
set -o pipefail  # trace ERR through pipes
installing_postgres   # calling function
