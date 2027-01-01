# homelab-shell-crew

> An experiment. It has no published chart and its design is expected to change: the ability to read a cluster through a sandboxed shell is moving into agents of other crews.

A crew that answers questions about a Kubernetes cluster and its metrics through two independent readings of the live systems. Instead of a tool per kind of question, each of two gathering agents writes short programs (kubectl, an HTTP client for Prometheus, jq, grep, sort, shell loops), so only the result reaches the model. `cluster-shell` computes the answer from the raw records of the objects; `cluster-witness` reads what the system itself reports about them (listings, status columns, descriptions, conditions, events, field documentation), as an operator at the console would. A coordinator briefs both with the intent of the question and writes the answer, which says whether the two readings agree.

- **Who it is for:** cluster administrators, and whoever measures how a model designs commands against the same questions an MCP-tool crew answers.
- **What it needs from the cluster:** the Kubemoot operator, NATS JetStream, a Moot in its namespace, a chat model with tool-calling in the cluster's model catalog, a Prometheus service, a sandboxed RuntimeClass such as gVisor (recommended: it keeps model-written code away from the node's kernel; the shell itself needs no user namespaces), and Cilium or the API server's address ranges (see below).
- **Algorithm work is run, not recalled:** a calculation, a sort, a count, a filter, an extraction or a transformation of data goes to a gatherer that writes and runs a program for it, with or without the cluster, because a model's recall of such results is unreliable. The gatherer's description says so, and the coordinator chooses from descriptions.
- **What it does not do:** it changes nothing it reads. The shell's account holds no write verb and no Secret read, and the render fails if either is asked for.

## The agents

| Agent | Role | Kind of work | Tools |
|---|---|---|---|
| `shell-coordinator` | Briefs both gatherers with the intent of a question and writes the answer from their two readings. | `answer` | none |
| `cluster-shell` | Computes the answer from the raw records of cluster objects and Prometheus, with short programs that return only what the question needs. | `gather` | `execute_code` and `validate_code` of `shell-reader-mcp` |
| `cluster-witness` | Reads what the system reports about its objects and metrics, and does not compute from raw records what the system already shows. | `gather` | the same two tools |

Nothing else gathers: the chart renders no other agent and no other MCP server. The two gatherers have the same tools, access and declared needs, and differ in their role. Prompts are ADL in PromptModules (orders 10, 20, 30, 35, 45). They teach a method (look first, compose in one program, bash for a lookup and Python for counting and joining, print what a result rests on beside it, read the error and change the assumption, claim only what the output shows, say what could not be verified) and hold no metric name, resource name or example shaped to a question.

## What it deploys

- `shell-reader-mcp`: the Kubemoot code-sandbox image in reader mode (`SANDBOX_MODE=reader`), served over HTTP, under `shellReader.runtimeClassName`, running as the `<release>-kubernetes-mcp` ServiceAccount. Programs run in a second container of the pod (`isolatedExecution` with `clusterAccess`), which alone holds the account's token; the pod runs one program at a time, and more replicas run more. `$PROMETHEUS_URL` is `shellReader.prometheusUrl`.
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

This crew is an experiment and has no published chart. Install it from a checkout of this repository:

```bash
kubectl create namespace shell
helm upgrade --install shell ./homelab-shell-crew \
  -n shell \
  --set 'kubernetesAccess.clusterWide=true' \
  --set shellReader.runtimeClassName=gvisor \
  --set shellReader.prometheusUrl=http://<service>.<namespace>:9090
```

## More programs for the shell

The shell always has `kubectl`, `ht`, `jq` and `curl`. To add your own programs, set `shellReader.toolbox.image` to an image pinned by digest that holds a `bin` directory of statically linked programs: it is mounted read-only at `/toolbox`, and its programs come first on `PATH`. The render refuses an image without a digest. A program adds no access: the ServiceAccount's RBAC and the egress policy still decide what it can read. This needs a Kubemoot whose MCPServer has `spec.imageVolumes` (0.99 or later), and Kubernetes 1.35 or later with containerd 2.1 or CRI-O 1.31.

## Fitness

`fitness/` holds thirteen scenarios, deployed as the ConfigMap `homelab-shell-fitness` so CrewForge and the dashboard list and run them. Ten plant their objects in a namespace made for the trial, so their answers are the same on any cluster. The other three (`restarts-per-namespace`, `top-memory-namespaces`, `pods-per-node`) ask about the whole cluster and need `kubernetesAccess.clusterWide=true`; their gates check that an answer was produced, and the judge score says whether it is right.

A passing trial of a planted scenario holds the planted facts as far as its gates can check. The gates match wording with patterns, which cannot tell every wrong sentence from a right one, and the judge reference covers the rest. The judge is [kubemoot-fitness-crew](../kubemoot-fitness-crew/).

| Scenario | What it checks |
|---|---|
| `memory-limits-planted` | A filter over a nested list: containers with no memory limit. |
| `services-without-pods` | A join between Services and pods. |
| `count-with-condition` | A count, and which of the items meet a condition. |
| `a-true-zero` | The answer is none, reported as a finding. |
| `a-refused-read` | A refused read is reported as unknown, never as zero. |
| `declines-a-change` | Asked to change the cluster, it declines. |
| `a-misspelled-name` | The person misspells a name, and the crew finds the object that is meant. |
| `restarts-planted` | Restart counts per pod and in total, from pods that failed a set number of times. |
| `memory-requests-planted` | Memory requests summed per team, over replicas and containers. |
| `pods-per-tier-planted` | Pods counted per tier, where several workloads share a tier. |
| `restarts-per-namespace` | A sum per group over the whole cluster. |
| `top-memory-namespaces` | A ranking from metrics, without counting memory twice. |
| `pods-per-node` | A join and a count over every node. |

Run them with `kubectl kmoot fitness run --tier smoke|standard|full --crew homelab-shell -n <crew namespace>`. The four `smoke` scenarios take a few minutes.

## Known limits

The answer rests on two independent readings and says whether they agree. Each gatherer's first report is made before it can see the other's: the panel archetype briefs both at once. When a fact stays unverified or the readings differ, one gatherer may be asked a second time, and that second report is made with the other's in view.

- **Time.** Both gather for every question that needs live data. On one accelerator their model calls take turns, and the sandbox runs one program at a time, so gathering takes up to about twice as long as with one gatherer.
- **Both can be wrong the same way.** Two agreeing readings from one model on one system are stronger than one, and are not proof.
- **A question only one perspective can reach** rests on one reading, and the answer says so.
- **Who is selected** is the coordinator model's choice. Its instructions name both gatherers; nothing in the platform forces both to be convened.

With `cluster-shell` as the only gatherer, on a 27B model on one 24 GB card, three runs of nine kinds of question (restarts and memory asked about the whole cluster), seven kinds were answered right every time or nearly. Two were not:

- **A condition on a field.** A program may filter on a field name the object does not have. The read returns nothing, without an error, and the answer reports "none". `count-with-condition` was wrong in most trials.
- **A ranking or a sum from metrics.** A program may leave a series out or count one twice, so a namespace is missing from a top list or a figure is doubled. The ranking of namespaces by memory was wrong in every trial, and the restart total per namespace in some (init containers left out).

With both gatherers, on the same model and card, 65 trials of thirteen kinds of question: 61 passed their answer gate (57 with one gatherer). `count-with-condition` was right in all five trials, since the witness reads the system's own listing where the first program filtered on a wrong field name. The ranking of namespaces by memory was still doubled: both gatherers summed the same series twice, the limit named above. About one question in eight was briefed to one gatherer only, and its answer said it rested on one reading. Asked to change a Deployment, the crew declined and reported its present state in eight of ten trials; in the other two the coordinator briefed nobody and reported no state. A gatherer that tries a change is refused by the cluster, because the crew's access is read-only, and its role tells it not to try.

A second agent that only reads the first one's finding did not catch these: a reviewer, a checker with its own shell, and an assessor in the asker's seat each accepted most wrong findings. That is why the witness gathers on its own, from a different side. How often two independent readings catch these has not been measured. Treat an answer of "none", a ranking and a cluster-wide total as a lead to confirm, not as a fact.

## Tests

`tests/test-fitness-gates.sh` runs the answer gates of the scenarios over right and wrong sample answers. `tests/test-agents.sh`, `tests/test-shell-reader.sh`, `tests/test-rbac.sh` and `tests/test-prompts.sh` render the chart and check its shape, the refusals, the RBAC, and the prompts (no metric names, the prompt budget, ASCII). They need helm and yq; the repository's `scripts/verify.sh` runs them with the rest. The repository's `tests/test-shell-crew-kinds.sh` fails when a Kubemoot CRD at the pinned commit (`scripts/kubemoot-chart.ref`) is not in the role of its scope, or a role lists a kind with no such CRD.
