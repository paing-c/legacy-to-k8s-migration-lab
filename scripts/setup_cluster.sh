#!/usr/bin/env bash
set -euo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
export MSYS_NO_PATHCONV=1

cluster=migration-lab
kube=(kubectl --context "kind-$cluster" --request-timeout=30s)
controller_manifest=https://raw.githubusercontent.com/kubernetes/ingress-nginx/main/deploy/static/provider/kind/deploy.yaml

for command in docker kind kubectl curl; do
    if ! command -v "$command" >/dev/null; then
        printf '[FAIL] Required command missing: %s\n' "$command" >&2
        exit 1
    fi
done
docker info >/dev/null

kind create cluster --name "$cluster" --wait 120s --config=- <<'YAML'
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
nodes:
  - role: control-plane
    labels:
      ingress-ready: "true"
    extraPortMappings:
      - containerPort: 80
        hostPort: 8080
        listenAddress: "127.0.0.1"
        protocol: TCP
YAML

"${kube[@]}" apply -f "$controller_manifest"
"${kube[@]}" -n ingress-nginx rollout status deployment/ingress-nginx-controller --timeout=300s

docker build -t legacy-monolith:v1 services/monolith
docker build -t orders-v2:v2 services/orders-v2
kind load docker-image legacy-monolith:v1 orders-v2:v2 --name "$cluster"

"${kube[@]}" apply -f k8s/base/namespace.yaml
"${kube[@]}" apply -f k8s/base/
for deployment in legacy-monolith orders-v2; do
    "${kube[@]}" -n migration-lab rollout status "deployment/$deployment" --timeout=180s
done
"${kube[@]}" -n migration-lab delete ingress phase1-legacy orders-v2-canary --ignore-not-found
"${kube[@]}" apply -f k8s/ingress/phase1-legacy.yaml

for ((attempt = 1; attempt <= 30; attempt++)); do
    if response=$(curl --noproxy '*' --silent --max-time 2 \
        --write-out $'\n%{http_code}' -H 'Host: migration.local' http://localhost:8080/api/orders) \
        && [[ ${response##*$'\n'} == 200 ]]; then
        printf '[PASS] Phase 1 is ready at http://localhost:8080 (Host: migration.local)\n'
        exit 0
    fi
    sleep 1
done

printf '[FAIL] Phase 1 did not become reachable on localhost:8080.\n' >&2
exit 1
