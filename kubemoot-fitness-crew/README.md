# kubemoot-fitness-crew

A small judge crew that scores fitness results. When a fitness scenario asserts `DEFER synthesis REFLECTS "<reference>"`, the Kubemoot operator sends the scenario's question, the crew's answer, and the reference to this crew, and records the returned score as the scenario's quality measure. Install it once per cluster if you run fitness scenarios or suites that use `REFLECTS`.

- **Who it is for:** whoever measures crews with fitness scenarios or suites on the cluster; the `REFLECTS` assertions of every crew in this repository need it.
- **What it does:** it scores how closely a crew's answer matches a reference answer, and flags fabrication, for the operator. People do not talk to it.
- **What it needs from the cluster:** at least one chat model with reasoning in the cluster's model catalog, ideally a large one, and NATS JetStream. The crew ships no Model objects and names no model server; see [The judge's model](#the-judges-model). No MCP server, no database, and no Secret.
- **What it does not do:** it does not answer questions, call tools, start fitness runs, or choose the references; it scores what the operator hands it.

## What it deploys

- **fitness-coordinator**, a coordinator that relays the judging task and returns the verdict. It never answers on its own.
- **fitness-judge**, a reasoning agent with no tools. It reads the comparison document the operator hands it and returns a JSON verdict per answer: a score, plus flags such as fabrication.
- The Crew, its CrewSchedulingPolicy, and PromptModules.

The Crew carries the label `kubemoot.ai/adl-keyword: REFLECTS`, which is how the operator finds the judge for that assertion. To judge a different keyword, change `crew.adlKeyword` and the judge prompt together.

## Install

Prerequisites are the same as for the other crews (the Kubemoot operator, NATS, and a `ModelServer`); see the [repository README](../README.md#install). The operator must select models from the cluster's model catalog. No database or MCP server is needed.

```bash
helm upgrade --install kubemoot-fitness \
  oci://ghcr.io/kubemoot/charts/kubemoot-fitness-crew \
  --version <version> \
  -n crew-kubemoot-fitness --create-namespace
```

## The judge's model

The judge takes its model from the cluster's model catalog (the Model objects in the operator namespace plus the models each ModelServer reports), as the other crews do. Its CrewSchedulingPolicy asks the catalog for:

- **Reasoning, as a hard need.** Every phase requires `capability/reasoning: "true"`. A cluster with no reasoning model cannot schedule the crew: the scheduler reports `FailedScheduling` on the CrewSchedulingPolicy and the Agents, naming the missing label.
- **The largest model, as a preference.** `qualityBias` 0.9 scores a large model 90, a medium one 20, and a small one 10, so the judge binds to the largest reasoning model in the catalog. A judge's scores are only as steady as its model; on a cluster with only small models the crew still runs, on the best of them.
- **The same model on every run.** Fitness scores are comparable only when the same model judged them. The policy reads only catalog labels (no `preferFaster`, because measured speed changes from run to run), the operator breaks ties by the smaller declared `vramMib` (an entry that declares none after those that do) and then by name, and both agents set `KUBEMOOT_MODEL_CANDIDATE_TOLERANCE` to 0, so a call never runs on a lower-scoring model that happens to be loaded. While the catalog does not change, the judge uses the same model.

One case needs a value. When the catalog holds more than one large reasoning model, they score the same, and a call may run on whichever is loaded. Label the one that should judge, on its Model in the operator namespace, and require that label:

```yaml
scheduling:
  requireLabels:
    kubemoot.ai/fitness-judge: "true"
```

Then only that model is a candidate. If it leaves the catalog, the crew cannot be scheduled instead of scoring with another model.

To change the judge's model, change the catalog: add the model to the cluster (a larger reasoning model takes over on its own) or move the label. Compare fitness results only between runs judged by the same model; the model each call ran on is recorded on its signal as `metadata.model`.

## The Moot for this crew

A Moot is the namespace's front door: a cluster-scoped resource, named for the project, that owns the namespace of that name and serves every crew in it; a namespace has one Moot. Who may ask, how callers sign in and which namespaces may reach the door are the Moot's `spec.door`, set once for the namespace. This chart never renders the Moot (a second crew chart in the same namespace would collide with it), so the installer applies it to the cluster once, after installing the crew: the operator has by then made a default Moot named `crew-kubemoot-fitness` for the namespace, and applying this one updates it. Applying it before the namespace exists also works, and the operator then creates the namespace. A Moot applied to a namespace that already exists and holds no crew is refused. The install notes remind you. A Crew that sets `spec.discussion.access`, `identity` or `network` is refused, so the chart sets none.

For this crew, named for the namespace you install it into (`crew-kubemoot-fitness` here):

```yaml
apiVersion: kubemoot.ai/v1alpha1
kind: Moot
metadata:
  name: crew-kubemoot-fitness
spec:
  door:
    access:
      # Every caller presents a Kubernetes token (a TokenReview); RBAC (get on this Crew) decides
      # who may ask. The operator's fitness runner presents one.
      tokenReview: true
      allowAnonymous: false
      # tokenAudiences: [...]   # audiences a token's aud must have one of, when you set them
```

The operator is always admitted when it generates network policies (`security.networkPolicies.enabled`, off by default), so the Moot needs no `network` rule: the judge is asked only by the operator. If another namespace's pods should ask this crew, add `spec.door.network.allowedIngress` with a namespace label selector for each. A Crew can narrow who may ask with `spec.discussion.restrictTo`; this crew sets none. Upgrading from a release that set `crew.discussion.access` or `network.allowedIngress`: move them into the Moot and remove them from your values (the chart no longer reads them).

## Egress

The `egress` value sets outbound network access for one tool server or agent at a time. Each entry is keyed by the rendered name of an Agent (`egress.agents`, here `fitness-judge` or `fitness-coordinator`) or an MCPServer (`egress.mcpServers`), and its value is copied as written into that resource's `spec.egress`. A field the Kubemoot operator adds to `spec.egress` later needs no chart change. An entry whose name matches no resource in this chart renders nothing and does not fail the install.

```yaml
egress:
  agents:
    fitness-judge:
      allowedHosts: ["api.example.com"]
      ports: [443]
```

This chart renders no tool server, so entries go under `agents`. The example lets the `fitness-judge` agent reach `api.example.com` on port 443, plus what the operator always allows (DNS, and for an agent the bus, gateway, and model servers). It needs a Kubemoot operator with egress policies, and the operator chart flag `security.networkPolicies.egress.mode: Declared`; without the flag `spec.egress` has no effect, and a workload without `spec.egress` is never restricted. Leave `egress` empty, the default, on a Kubemoot release that has no `spec.egress` field: the chart then renders the same manifests as before. See the Kubemoot documentation page on network policies for the fields and how host names are enforced on each network plugin.

### Default egress for every agent

`egress.agentsDefault` sets one `spec.egress` for all the chart's Agents at once. Unset (the default) it changes nothing. When set, every Agent the chart renders gets it as `spec.egress`, unless `egress.agents.<name>` names that Agent: the per-agent entry then wins entirely, with no merging of fields, and the other agents keep the default. MCP servers never take the default; set them under `egress.mcpServers`.

```yaml
egress:
  agentsDefault: {}
  agents:
    some-agent:
      allowedHosts: ["api.example.com"]
      ports: [443]
```

`agentsDefault: {}` renders `egress: {}` on every Agent, which limits each one to Kubemoot's automatic allows (DNS, the bus, the crew's gateway, its model servers, the query service, and the placement service) under `security.networkPolicies.egress.mode: Declared`. An agent that needs more has its own entry, as `some-agent` does above. A non-empty default, for example an `allowedHosts` list, is copied as written. An empty per-agent entry (`{}`) also counts as naming that Agent, so it beats a non-empty default.

## Prompts

The Crew names its archetype in `spec.archetype`: `panel`, the coordinator-facilitated flow. The archetype carries the behavior every panel crew shares (how the coordinator opens a turn and settles it, how agents take part, the signal vocabulary, the recheck round), and the files below keep what is this crew's own: its audience and register, its lanes, its domain rules and its tools discipline.

The crew's prompts are markdown files in the chart, not text inside YAML:

- `prompts/crew/` holds the text more than one agent reads, and the crew's shared text: `CREW.md`, `participation.md`, `synthesis.md` and `careful-worker.md`. `careful-worker.md` replaces the base layer's file of that name (declared too): the judge is measured without the base file's assumption and unsure lines, which conflict with a verdict that is one JSON object, so it holds only what a judge needs. Both fitness agents load these crew files. `participation.md` replaces the panel archetype's file of that name on purpose (scripts/declared-prompt-overrides.txt declares it): the judge never says `NOTHING_TO_ADD`, never stands aside and answers only in its JSON verdict format. `synthesis.md` also replaces the panel file of that name (declared too): the crew's answer is the judge's JSON verdict relayed unchanged, which panel's rule against JSON would contradict. The coordinator's `AGENT.md` holds the selection and the settling.
- `prompts/agents/<agent>/` holds the text of one agent, in a folder named for the agent.
- `prompts/order.yaml` gives each module its `spec.order`, which sets where its text sits among the files of its layer.

Each file opens with frontmatter (`name`, a one-line `description`, and `use: system`), then the text, which is ADL. `templates/promptmodules.yaml` renders one PromptModule for each file: the module is named for the file without `.md` (`CREW.md` takes the chart's name and `AGENT.md` the name of its agent's folder), so each agent's `promptRefs` name the modules, and `spec.file` names the file. The module carries the label `kubemoot.ai/layer` (`crew` or `agent`) and, for an agent file, `kubemoot.ai/agent`. Every file is rendered as it is written. The operator reads the frontmatter and does not pass it to the agent, so an agent is told the words after it.

To change what an agent is told, edit its file and open a pull request: the render tests and the prompt checks read these files through the rendering. To give the crew other words for a base behavior the Kubemoot operator ships (a file such as `ratify.md`), add a file of that name under `prompts/crew/` with the base file's `use`, `placeholders` and `marker` in its frontmatter, give it a line in `prompts/order.yaml`, and add its module name to the `promptRefs` of the agents that should use it. The same file name in a higher layer replaces the base or archetype file entirely, so a crew gives its other files names of their own and keeps only words that are its own: what every crew of the archetype shares is written once in the archetype. [Prompt Layers](https://kubemoot.org/docs/concepts/prompt-layers/) explains the four layers, the merge and what the webhook refuses.

`scripts/check-prompt-files.sh` checks that the files, their frontmatter and the rendering agree, and `scripts/check-shared-statements.sh` checks that no crew file repeats a statement or a file name of the archetype or base files of the Kubemoot operator chart.

## Fitness

`fitness/` holds three scenarios that test the judge itself: it scores a correct answer high, flags a fabricated one, and handles a method-regime question. The chart deploys them with the crew as one ConfigMap, `kubemoot-fitness-fitness`, labeled `kubemoot.ai/crew` and `kubemoot.ai/fitness-kind: scenarios`, so CrewForge and the dashboard list them; nothing runs until someone starts a run. Assemble them into one suite with [`scripts/build-suite.py`](../scripts/build-suite.py):

```bash
python3 scripts/build-suite.py kubemoot-fitness-crew/fitness \
  --namespace crew-kubemoot-fitness --crew-ref kubemoot-fitness --name judge-check --iterations 3
```
