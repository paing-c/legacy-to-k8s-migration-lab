#!/usr/bin/env bash
set -euo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
export MSYS_NO_PATHCONV=1

kube=(kubectl --context kind-migration-lab --namespace migration-lab --request-timeout=30s)
base_url=http://localhost:8080
legacy_pattern='"served_by"[[:space:]]*:[[:space:]]*"legacy-monolith"'
orders_pattern='"served_by"[[:space:]]*:[[:space:]]*"orders-v2"'

backend_for() {
    local endpoint=$1 response status body
    if ! response=$(curl --noproxy '*' --silent --show-error --max-time 5 \
        -H 'Host: migration.local' --write-out $'\n%{http_code}' "$base_url$endpoint"); then
        printf '[FAIL] %s transport error\n' "$endpoint" >&2
        return 1
    fi
    status=${response##*$'\n'}
    body=${response%$'\n'*}
    if [[ $status != 200 ]]; then
        printf '[FAIL] %s returned HTTP %s\n' "$endpoint" "$status" >&2
        return 1
    fi
    if [[ $body =~ $legacy_pattern ]]; then
        printf 'legacy-monolith\n'
    elif [[ $body =~ $orders_pattern ]]; then
        printf 'orders-v2\n'
    else
        printf '[FAIL] %s response has an unexpected served_by value\n' "$endpoint" >&2
        return 1
    fi
}

sample() {
    local endpoint=$1 total=$2 expected=$3
    local i backend legacy=0 modern=0 failed=0
    for ((i = 0; i < total; i++)); do
        if backend=$(backend_for "$endpoint"); then
            case "$backend" in
                legacy-monolith) legacy=$((legacy + 1)) ;;
                orders-v2) modern=$((modern + 1)) ;;
            esac
        else
            failed=$((failed + 1))
        fi
    done

    printf '%s (%d requests) | legacy-monolith=%d orders-v2=%d failed=%d\n' \
        "$endpoint" "$total" "$legacy" "$modern" "$failed"
    if ((failed == 0)); then
        case "$expected" in
            legacy) if ((legacy == total)); then return 0; fi ;;
            modern) if ((modern == total)); then return 0; fi ;;
            split) if ((legacy > 0 && modern > 0)); then return 0; fi ;;
        esac
    fi
    printf '[FAIL] %s did not meet the %s routing expectation\n' "$endpoint" "$expected" >&2
    return 1
}

printf '\nPhase 1 — 100%% legacy\n'
"${kube[@]}" delete ingress phase1-legacy orders-v2-canary --ignore-not-found
"${kube[@]}" apply -f k8s/ingress/phase1-legacy.yaml
sleep 5
sample /api/orders 20 legacy
sample /api/users 20 legacy
printf '[PASS] Both routes served entirely by legacy-monolith\n'

printf '\nPhase 2 — 20%% orders canary\n'
"${kube[@]}" apply -f k8s/ingress/phase2-canary.yaml
sleep 5
sample /api/orders 50 split
sample /api/users 20 legacy
printf '[PASS] Both backends served orders and legacy-monolith served all users\n'

printf '\nPhase 3 — 100%% orders cutover\n'
(
    "${kube[@]}" apply -f k8s/ingress/phase3-cutover.yaml
    "${kube[@]}" delete ingress orders-v2-canary --ignore-not-found
    sleep 5
) &
cutover_pid=$!
transition_failed=0
while kill -0 "$cutover_pid" 2>/dev/null; do
    backend_for /api/orders >/dev/null || transition_failed=1
    users_backend=$(backend_for /api/users) || transition_failed=1
    if [[ $users_backend != legacy-monolith ]]; then
        transition_failed=1
    fi
    sleep 0.2
done
wait "$cutover_pid"
if ((transition_failed)); then
    printf '[FAIL] At least one request failed during the cutover or users routing changed\n' >&2
    exit 1
fi

sample /api/orders 30 modern
sample /api/users 10 legacy
printf '[PASS] All phases verified. Zero failed requests during and after cutover.\n'
