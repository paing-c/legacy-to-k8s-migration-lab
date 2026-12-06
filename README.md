# Legacy-to-Kubernetes Migration Lab

This lab demonstrates a **Strangler Fig migration** from a FastAPI monolith to Kubernetes with **zero failed requests observed during the sampled orders cutover**. A new Orders v2 service takes over `/api/orders` in stages while `/api/users` stays on the monolith. Clients keep the same host and API paths throughout.

The lab runs entirely on local Kind at **$0 in cloud infrastructure costs**. It builds and loads Docker images locally and uses Ingress NGINX to move orders traffic from 100% legacy, through a weighted 20% canary, to 100% Orders v2.

For cloud and DevOps migration work, the lab shows how to deploy legacy and modern workloads side by side, limit initial exposure to a replacement service, verify an unaffected route, and check availability while changing live routing. Each Deployment runs two non-root replicas with readiness and liveness probes on `/healthz`.

## Architecture

The diagram shows the Phase 2 canary and the Phase 3 cutover. The edge labels are configured traffic weights.

```mermaid
flowchart LR
    client["Client (Host: migration.local)"] -->|"localhost:8080"| nginx["NGINX Ingress"]
    nginx -->|"/api/users"| users["users-legacy"]
    nginx -->|"/api/orders"| orders["orders-primary"]
    nginx -->|"/api/orders · Phase 2 only"| canary["orders-v2-canary"]

    users -->|"100% in all phases"| usersSvc["Service: legacy-users"]
    orders -->|"80% in Phase 2"| ordersSvc["Service: legacy-orders"]
    canary -->|"20% in Phase 2"| v2Svc["Service: orders-v2"]
    orders -->|"100% in Phase 3"| v2Svc

    usersSvc --> legacy["Deployment: legacy-monolith"]
    ordersSvc --> legacy
    v2Svc --> modern["Deployment: orders-v2"]
```

All three Services expose port `80` and target container port `8000` in the `migration-lab` namespace. Both legacy Services select the same monolith pods.

## Engineering highlight: isolating the canary upstream

During Phase 2, roughly 20% of `/api/users` requests returned HTTP 404 even though the canary rule declared only `/api/orders`. Both paths pointed to the same legacy Service and port, so Ingress NGINX resolved them to the same primary upstream. The controller matched the canary by host and path, then attached the alternative backend to that shared upstream. The balancer could therefore select Orders v2 for a users request. Orders v2 has no `/api/users` handler, so it returned 404. [Ingress NGINX controller](https://github.com/kubernetes/ingress-nginx/blob/main/internal/ingress/controller/controller.go) · [NGINX Lua balancer](https://github.com/kubernetes/ingress-nginx/blob/main/rootfs/etc/nginx/lua/balancer.lua)

The fix gives each path its own Service identity. `users-legacy` targets `legacy-users`, and `orders-primary` starts on `legacy-orders`. NGINX sees separate upstreams even though both Services select `app: legacy-monolith`. The alternative backend now attaches only to the orders upstream. In the captured canary run, all 20 users requests went to the monolith with zero failures while both backends served orders.

## Quick start

1. Install Git, Bash, Docker, Kind, `kubectl`, and `curl`. Start Docker with Linux containers and make sure local port `8080` is free. On Windows, run the commands from Git Bash. The initial setup needs internet access for the controller manifest, container images, and Python dependencies.

2. Clone the repository and create the cluster.

   ```bash
   git clone https://github.com/paing-c/legacy-to-k8s-migration-lab.git
   cd legacy-to-k8s-migration-lab
   ./scripts/setup_cluster.sh
   ```

   The setup script creates the Kind cluster `migration-lab`, installs Ingress NGINX, builds and loads `legacy-monolith:v1` and `orders-v2:v2`, waits for both Deployments, and applies Phase 1. Look for `[PASS] Phase 1 is ready`. The lab binds its HTTP port to loopback and uses the archived Ingress NGINX controller to reproduce its canary behavior. [Ingress NGINX retirement](https://github.com/kubernetes/ingress-nginx#ingress-nginx-retirement)

3. Check the resources and send requests using the Ingress host header. No local hosts-file entry is required.

   ```bash
   kubectl --context kind-migration-lab -n migration-lab get pods,svc,ingress
   curl -i -H 'Host: migration.local' http://localhost:8080/api/users
   curl -i -H 'Host: migration.local' http://localhost:8080/api/orders
   ```

   In Phase 1, both API responses report `served_by: legacy-monolith` and version `1.0-legacy`.

## Automated three-phase migration verification

```bash
./scripts/run_migration.sh
```

The script resets the routing to Phase 1, runs all three phases, and counts responses by their `served_by` field. It fails on transport errors, non-200 responses, unexpected backends, or a routing assertion failure.

| Phase | Expected routing | Automated checks |
| --- | --- | --- |
| [1. Legacy](k8s/ingress/phase1-legacy.yaml) | Both paths go to the monolith through separate Services. | Send 20 orders and 20 users requests. Every response must come from `legacy-monolith`. |
| [2. Weighted canary](k8s/ingress/phase2-canary.yaml) | Orders target an 80% legacy / 20% Orders v2 split. Users stay on legacy. | Send 50 orders requests and report the exact count for each backend. Both must receive traffic. All 20 users requests must reach `legacy-monolith`. |
| [3. Cutover](k8s/ingress/phase3-cutover.yaml) | `orders-primary` sends all orders to `orders-v2`. The canary Ingress is removed and users stay on legacy. | Sample both routes while applying the change. Then confirm all 30 orders requests reach `orders-v2`, all 10 users requests reach `legacy-monolith`, and no sampled request fails. |

The 20% canary is a configured weight, so a 50-request sample can produce a different percentage. The screenshot below shows 12 of 50 orders requests reaching Orders v2. Success ends with `[PASS] All phases verified. Zero failed requests during and after cutover.`

## Clean teardown

```bash
./scripts/teardown.sh
```

This deletes the Kind cluster named `migration-lab` and its Kubernetes resources.

## Tests and repository layout

The [CI workflow](.github/workflows/ci.yml) runs on pushes and pull requests targeting `main`. It runs Ruff, invokes pytest separately for each service because both test files are named `test_main.py`, and runs ShellCheck on the Bash scripts.

To run the Python checks locally, use Python 3.12 in an active virtual environment:

```bash
python -m pip install -r services/monolith/requirements.txt -r services/orders-v2/requirements.txt
ruff check services/
python -m pytest services/monolith/test_main.py
python -m pytest services/orders-v2/test_main.py
```

| Path | Contents |
| --- | --- |
| [`services/monolith/`](services/monolith/) | Legacy FastAPI app, Dockerfile, dependencies, and three endpoint tests |
| [`services/orders-v2/`](services/orders-v2/) | Extracted FastAPI orders app, Dockerfile, dependencies, and two endpoint tests |
| [`k8s/base/`](k8s/base/) | Namespace, Deployments, and ClusterIP Services |
| [`k8s/ingress/`](k8s/ingress/) | Legacy routing, weighted canary, and cutover manifests |
| [`scripts/`](scripts/) | Cluster setup, migration verification, and teardown |

## Verification screenshots

![Pytest terminal output showing three monolith tests and two Orders v2 tests passing](docs/screenshots/01-pytest-passed.png)

*1. All five endpoint tests passed across the two pytest runs.*

![Kind setup terminal output showing the images loaded, both deployments rolled out, and Phase 1 ready](docs/screenshots/02-cluster-and-phase1-ready.png)

*2. Initial setup capture showing both Deployments ready and the Phase 1 endpoint reachable on port 8080. This capture predates the Service split.*

![Migration terminal output showing 38 legacy and 12 Orders v2 canary responses, followed by a successful cutover](docs/screenshots/03-strangler-fig-migration-pass.png)

*3. The canary served 12 of 50 orders requests from Orders v2. All users requests stayed on the monolith, and the cutover checks reported zero failures.*
