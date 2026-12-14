#!/usr/bin/env bash
# Usage: ./poc.sh <command>; run without arguments for the list.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

CLUSTER=kubeflow-poc
NS=ml-poc
NODE_IMAGE=kindest/node:v1.35.8@sha256:07b2536e30b803ed61d1677a79df6115f798ce64c80f9e22f6ed45afd09323c0
KIND_VERSION=v0.33.0
KUBECTL_VERSION=v1.35.8
HELM_VERSION=v3.22.2
CERT_MANAGER_VERSION=v1.21.3
KSERVE_VERSION=v0.21.0
PORT=${PORT:-8080}

export PATH="$PWD/bin:$PATH"
k() { kubectl --context "kind-$CLUSTER" "$@"; }
log() { printf '\n==> %s\n' "$*"; }
die() { echo "error: $*" >&2; exit 1; }

# Webhooks can refuse connections for a few seconds after their pod is Ready.
retry() {
  local i
  for i in {1..12}; do "$@" && return 0; echo "retrying ($i/12)..."; sleep 5; done
  return 1
}

tools() {
  mkdir -p bin
  [[ -x bin/kind ]] || { curl -fsSLo bin/kind "https://kind.sigs.k8s.io/dl/$KIND_VERSION/kind-linux-amd64"; chmod +x bin/kind; }
  [[ -x bin/kubectl ]] || { curl -fsSLo bin/kubectl "https://dl.k8s.io/release/$KUBECTL_VERSION/bin/linux/amd64/kubectl"; chmod +x bin/kubectl; }
  [[ -x bin/helm ]] || curl -fsSL "https://get.helm.sh/helm-$HELM_VERSION-linux-amd64.tar.gz" | tar xz -C bin --strip-components=1 linux-amd64/helm
}

up() {
  docker info >/dev/null 2>&1 || die "Docker is not running or you are not in the docker group"
  log "Installing CLI tools into ./bin"; tools

  log "Creating kind cluster"
  kind get clusters 2>/dev/null | grep -qx "$CLUSTER" ||
    kind create cluster --config cluster/kind.yaml --image "$NODE_IMAGE" --wait 180s

  log "Installing cert-manager $CERT_MANAGER_VERSION (needed by KServe)"
  k apply --server-side -f "https://github.com/cert-manager/cert-manager/releases/download/$CERT_MANAGER_VERSION/cert-manager.yaml" >/dev/null
  k -n cert-manager wait deploy --all --for=condition=Available --timeout=300s

  log "Installing Kubeflow Trainer"
  k apply --server-side --force-conflicts -k cluster/trainer >/dev/null
  k -n kubeflow-system wait deploy --all --for=condition=Available --timeout=300s

  log "Installing KServe $KSERVE_VERSION"
  local charts="https://github.com/kserve/kserve/releases/download/$KSERVE_VERSION"
  local h=(helm --kube-context "kind-$CLUSTER" upgrade --install --namespace kserve --create-namespace)
  "${h[@]}" kserve-crd "$charts/helm-chart-kserve-crd-$KSERVE_VERSION.tgz" >/dev/null
  retry "${h[@]}" kserve "$charts/helm-chart-kserve-resources-$KSERVE_VERSION.tgz" -f cluster/kserve-values.yaml --wait --timeout 5m >/dev/null

  log "Creating namespace, model storage and runtimes"
  retry k apply -k training
  retry k apply -f serving/runtime.yaml
}

train() {
  local version=${1:-v$(date +%Y%m%d-%H%M%S)} job
  [[ $version =~ ^[a-z0-9]([a-z0-9-]{0,28}[a-z0-9])?$ ]] || die "version must be lowercase letters, digits and dashes (max 30)"
  [[ ${REG_C:-1.0} =~ ^[0-9]+(\.[0-9]+)?$ ]] || die "REG_C must be a positive number"
  job=iris-$version
  ! k -n $NS get trainjob "$job" >/dev/null 2>&1 || die "$version already exists; pick another version"

  log "Training $version"
  k apply -k training >/dev/null   # picks up edits to train.py
  sed "s/__VERSION__/$version/g; s/__REG_C__/${REG_C:-1.0}/g" training/trainjob.yaml | k create -f -
  local state=
  for _ in {1..150}; do
    state=$(k -n $NS get trainjob "$job" -o jsonpath='{range .status.conditions[?(@.status=="True")]}{.type}{"\n"}{end}')
    [[ $state == *Complete* || $state == *Failed* ]] && break
    sleep 2
  done
  k -n $NS logs -l "jobset.sigs.k8s.io/jobset-name=$job" --tail=50 || true
  [[ $state == *Complete* ]] || die "training did not complete (state: ${state:-timeout})"
  echo "Trained $version. Deploy it with: ./poc.sh serve $version"
}

latest() {
  k -n $NS get trainjob --sort-by=.metadata.creationTimestamp \
    -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.conditions[?(@.type=="Complete")].status}{"\n"}{end}' |
    awk '$2=="True"{v=$1} END{sub(/^iris-/,"",v); print v}'
}

serve() {
  local version=${1:-$(latest)}
  [[ -n $version ]] || die "no completed training run; run ./poc.sh train first"
  [[ $(k -n $NS get trainjob "iris-$version" -o jsonpath='{.status.conditions[?(@.type=="Complete")].status}') == True ]] ||
    die "$version has no completed training run"

  log "Serving $version"
  sed "s/__VERSION__/$version/g" serving/inferenceservice.yaml | k apply -f -
  # Wait for the Deployment to carry this version, then for its rollout.
  for _ in {1..60}; do
    k -n $NS get deploy iris-predictor -o yaml 2>/dev/null | grep -q "iris/$version\$" && break
    sleep 2
  done
  k -n $NS rollout status deploy/iris-predictor --timeout=300s
  # Port-forward may pick a pod that is shutting down, so wait until the old one is gone.
  for _ in {1..60}; do
    [[ $(k -n $NS get pods -l serving.kserve.io/inferenceservice=iris -o name | wc -l) == 1 ]] && break
    sleep 2
  done
  k -n $NS wait isvc/iris --for=condition=Ready --timeout=120s
}

predict() {
  local data=${1:-'{"instances": [[5.1,3.5,1.4,0.2],[5.9,2.8,4.5,1.3],[6.7,3.0,5.8,2.2]]}'} pf pflog
  pflog=$(mktemp)
  # Call kubectl directly: backgrounding k() would make $! a subshell, and killing
  # that would leave the port-forward running.
  kubectl --context "kind-$CLUSTER" -n $NS port-forward --address 127.0.0.1 svc/iris-predictor "$PORT:80" >"$pflog" 2>&1 &
  pf=$!
  trap "kill $pf 2>/dev/null || true; rm -f '$pflog'" EXIT
  for _ in {1..30}; do
    grep -q "Forwarding from 127.0.0.1" "$pflog" && break
    kill -0 $pf 2>/dev/null || { cat "$pflog" >&2; die "port-forward failed; if port $PORT is in use, try PORT=9090 ./poc.sh predict"; }
    sleep 0.5
  done
  curl -fsS -H 'Content-Type: application/json' -d "$data" "http://127.0.0.1:$PORT/v1/models/iris:predict"
  echo
  echo "(0=setosa 1=versicolor 2=virginica)"
}

status() {
  k -n $NS get trainjob,isvc,pods
}

down() { kind delete cluster --name "$CLUSTER"; }

case ${1:-} in
  up|train|serve|predict|status|down) "$@" ;;
  all) up; train; serve; predict ;;
  *) cat <<'H'
./poc.sh all                 up + train + serve + predict
./poc.sh up                  create the cluster and install Kubeflow Trainer + KServe
./poc.sh train [version]     train a model (REG_C=0.1 sets the regularisation strength)
./poc.sh serve [version]     deploy a trained version (default: latest)
./poc.sh predict [json]      send a prediction request
./poc.sh status              show training runs, service and pods
./poc.sh down                delete the cluster and all models
H
  ;;
esac
