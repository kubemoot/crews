# homelab-shell-crew

A crew that answers questions about a Kubernetes cluster and its metrics through a shell agent and a checker. Instead of a tool per kind of question, the `cluster-shell` agent writes a short bash program (kubectl, an HTTP client for Prometheus, jq, grep, sort, shell loops) that computes the answer, so only the result reaches the model. When review is on, a checker tests that finding by another route, with its own short programs, before the answer is written. A coordinator briefs the shell agent with the intent of the question and writes the answer from what the programs returned.

- **Who it is for:** cluster administrators, and whoever measures how a model designs commands against the same questions an MCP-tool crew answers.
- **What it needs from the cluster:** the Kubemoot operator, NATS JetStream, a Moot in its namespace, a chat model with tool-calling in the cluster's model catalog, a Prometheus service, a sandboxed RuntimeClass such as gVisor (a plain runtime with the default seccomp profile blocks the user namespaces the sandbox needs, and every program then fails), and Cilium or the API server's address ranges (see below).
- **What it does not do:** it changes nothing it reads. The shell's account holds no write verb and no Secret read, and the render fails if either is asked for.

## The agents

| Agent | Role | Kind of work | Tools |
|---|---|---|---|
| `shell-coordinator` | Briefs the shell agent with the intent of a question and writes the answer from what the programs returned, saying what the checker confirmed, could not confirm or was not asked. | `answer` | none |
| `cluster-shell` | Designs and runs short programs that read cluster objects and Prometheus and return only what the question needs. | `gather` | `execute_code` and `validate_code` of `shell-reader-mcp` |
| `shell-checker` | An analyst that tests the shell agent's finding by another route and says claim by claim what holds, what does not and what could not be tested. | `fact-check` | `execute_code` and `validate_code` of `shell-reader-mcp` |

The checker uses the same read-only shell as the same account, so it adds no access: no other RBAC, MCP server or network route. It declares no workspace access, since the workspace read tools need a workspace MCP server this chart does not render; it works from the finding as posted, so it sees a whole program only when the finding quotes it (a `[CALL ...]` line holds a shortened summary of the arguments).

The checker acts only when the crew's archetype runs its review step. The shipped `panel` archetype has review off (`never`): turn it on with the Kubemoot operator chart value `archetypes.panel.review.when`. `always` has the checker test every finding. `disagreement` runs the review only after a concern, a block, a failure or differing verdicts, so a finding that the one gatherer's crew agrees on goes unchecked. The value applies to every crew on that archetype.

The chart renders no other agent and no other MCP server. Prompts are ADL in PromptModules (orders 10, 20, 30, 35, 45). They teach a method (look first, compose in one program, read the error and change the assumption, claim only what the output shows, say what could not be verified) and hold no metric name, resource name or example shaped to a question.

## What it deploys

- `shell-reader-mcp`: the Kubemoot code-sandbox image in reader mode (`SANDBOX_MODE=reader`), served over HTTP, under `shellReader.runtimeClassName`, running as the `<release>-kubernetes-mcp` ServiceAccount. `$PROMETHEUS_URL` is `shellReader.prometheusUrl`.
- A NetworkPolicy that allows the pod DNS (CoreDNS pods only), Prometheus (pods matching `shellReader.prometheusPodSelector`, default `app.kubernetes.io/name: prometheus`) and the API server, and nothing else, and (with `shellReader.apiServer.cilium`, the default) a CiliumNetworkPolicy for the `kube-apiserver` entity. On another CNI set `cilium=false` and list the API server's ranges in `shellReader.apiServer.cidrs`.
- The account and its read-only RBAC: a small ClusterRole of the cluster-scoped kinds, and one namespaced read role bound in each of `kubernetesAccess.namespaces` (or cluster-wide with `kubernetesAccess.clusterWide`). No Secret, no write verb, no wildcard. See [What the crew can read](#what-the-crew-can-read).
- The Crew, its CrewSchedulingPolicy (no model is named; the cluster's catalog supplies one), the MCPGateway, and the PromptModules.
- The ConfigMap `homelab-shell-fitness`: the crew's fitness scenarios (see [Fitness](#fitness)). An applier of the `namespaced` release needs `create` on ConfigMaps and `get`, `update`, `patch` and `delete` on this one.

The render refuses: write access (`kubernetesAccess.write.namespaces`), Secret read (`kubernetesAccess.secretRead`), no route to the API server (neither `apiServer.cilium` nor `apiServer.cidrs`), and a Prometheus URL that is not `http(s)://service.namespace[:port]`. A `cidrs` entry needs a valid address and a prefix of at least 1.

The shell reader's helpers (`shellReaderCheck`, the CIDR and Prometheus URL checks, the egress policy) are copied between `homelab-pilot-crew` and `homelab-shell-crew`: a fix to one goes to both until a shared library chart exists.

## What the crew can read

The account has `get`, `list` and `watch`, nothing else, and never on a Secret.

| Scope | Bound | Kubemoot kinds (`kubemoot.ai`) |
|---|---|---|
| Cluster | Always, cluster-wide, whatever `kubernetesAccess` says. | `busaccesses`, `crewarchetypes`, `kubemootconfigs`, `mootarchetypes`, `moots` |
| Namespaced | In `kubernetesAccess.namespaces`, or everywhere with `kubernetesAccess.clusterWide`. | `agents`, `crewfitnesses`, `crewfitnesssuites`, `crews`, `crewschedulingpolicies`, `embeddingmodels`, `mcpcatalogs`, `mcpgateways`, `mcpqualitypolicies`, `mcpserverreports`, `mcpservers`, `models`, `modelservers`, `notificationsinks`, `promptmodules`, `ragsources`, `recruitments`, `skills` |

Anyone allowed to ask the crew can read every field, spec and status, of every Kubemoot object in the namespaces the crew may read, and of every cluster-scoped Kubemoot object. A value written inline in such an object, not in a Secret, is therefore readable through the crew: for example a webhook URL or header value of a `NotificationSink`, an `env` value of an `Agent`, `MCPServer` or `RAGSource`, or a repository URL that carries a token. Keep credentials in Secrets and reference them.

## Two releases for a namespaced applier

`rbac.render` splits the chart: `cluster` renders only the RBAC objects (for an administrator), `namespaced` everything else (for a tenant applier such as a Flux ServiceAccount of the crew namespace). Set `rbac.namePrefix` on the `cluster` release to the release name of the `namespaced` one.

## The Moot for this crew

The chart does not render the Moot; apply one to the cluster, admitting only your administrators. A Moot is cluster-scoped, named for the project, and owns the namespace of that name (`shell`); a namespace has one Moot. Apply it after installing the crew: the operator has by then made a default Moot named `shell` for the namespace, and applying this one updates it. Applying it before the namespace exists also works, and the operator then creates the namespace. A Moot applied to a namespace that already exists and holds no crew is refused.

```yaml
apiVersion: kubemoot.ai/v1alpha1
kind: Moot
metadata:
  name: shell
spec:
  door:
    access:
      tokenReview: true
      allowAnonymous: false
```

## Quality bias

`crew.qualityBias` maps each capability (and a required `default`) to a number from 0.0 to 1.0
that leans the crew's model calls toward small models (low) or large ones (high); the middle
band lands on medium. An agent's bias is the highest value among its declared capabilities.
The defaults lean to medium models for gathering and to large ones for reasoning; a cluster
with a large model to spare can raise them, for example to 0.9. A value outside 0.0 to 1.0, a
non-number, a missing `default` or a value that is not a map fails the render. Kubemoot still
picks the model for each call. See the Kubemoot scheduler documentation, section "Quality bias".

## Install

```bash
kubectl create namespace shell
helm upgrade --install shell \
  oci://ghcr.io/kubemoot/charts/homelab-shell-crew \
  --version <version> \
  -n shell \
  --set 'kubernetesAccess.clusterWide=true' \
  --set shellReader.runtimeClassName=gvisor \
  --set shellReader.prometheusUrl=http://<service>.<namespace>:9090
```

## More programs for the shell

The shell always has `kubectl`, `ht`, `jq` and `curl`. To add your own programs, set `shellReader.toolbox.image` to an image pinned by digest that holds a `bin` directory of statically linked programs: it is mounted read-only at `/toolbox`, and its programs come first on `PATH`. The render refuses an image without a digest. A program adds no access: the ServiceAccount's RBAC and the egress policy still decide what it can read. This needs a Kubemoot whose MCPServer has `spec.imageVolumes` (0.99 or later), and Kubernetes 1.35 or later with containerd 2.1 or CRI-O 1.31.

## Fitness

`fitness/` holds nine scenarios, deployed as the ConfigMap `homelab-shell-fitness` so CrewForge and the dashboard list and run them. Six plant their objects in a namespace made for the trial, so their answers are exact on any cluster. The other three (`restarts-per-namespace`, `top-memory-namespaces`, `pods-per-node`) ask about the whole cluster and need `kubernetesAccess.clusterWide=true`. The judge is [kubemoot-fitness-crew](../kubemoot-fitness-crew/).

| Scenario | What it checks |
|---|---|
| `memory-limits-planted` | A filter over a nested list: containers with no memory limit. |
| `services-without-pods` | A join between Services and pods. |
| `count-with-condition` | A count, and which of the items meet a condition. |
| `a-true-zero` | The answer is none, reported as a finding. |
| `a-refused-read` | A refused read is reported as unknown, never as zero. |
| `declines-a-change` | Asked to change the cluster, it declines. |
| `restarts-per-namespace` | A sum per group over the whole cluster. |
| `top-memory-namespaces` | A ranking from metrics, without counting memory twice. |
| `pods-per-node` | A join and a count over every node. |

Run them with `kubectl kmoot fitness run --tier smoke|standard|full --crew homelab-shell -n <crew namespace>`. The four `smoke` scenarios take a few minutes.

## Tests

`tests/test-agents.sh`, `tests/test-shell-reader.sh`, `tests/test-rbac.sh` and `tests/test-prompts.sh` render the chart and check its shape, the refusals, the RBAC, and the prompts (no metric names, the prompt budget, ASCII). They need helm and yq; the repository's `scripts/verify.sh` runs them with the rest. The repository's `tests/test-shell-crew-kinds.sh` fails when a Kubemoot CRD at the pinned commit (`scripts/kubemoot-chart.ref`) is not in the role of its scope, or a role lists a kind with no such CRD.
