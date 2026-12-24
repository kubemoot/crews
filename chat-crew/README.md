# chat-crew

A basic conversation crew: it answers general questions, explains things simply, follows up on what was said earlier, and asks when a request is unclear. It calls no tools, so it is the plainest crew a person can talk to, and the baseline other crews and experiments are measured against.

- **Who it is for:** anyone who wants a general chat crew on Kubemoot, and crews that need a conversation partner, such as the [coach crew](../coach-crew/) in a proving-ground Moot.
- **What it answers:** general questions, "explain it simply" requests, follow-ups that depend on earlier turns, and unclear requests (it asks one clarifying question before guessing).
- **What it needs from the cluster:** the Kubemoot operator, NATS JetStream, and one chat model in the cluster's model catalog. No tool-calling, no reasoning label, no GPU: it runs on a small CPU model and answers better on a larger one. No MCP server, no database, no Secret.
- **What it does not do:** it has no tools and no data source. It answers from what the model knows and from the conversation, says so when it is unsure, and cannot look anything up.

## What it deploys

- **chat-coordinator**, which reads the conversation, hands the turn to a specialist, and writes the reply.
- **talker**, which holds the conversation and answers from what it knows and from the earlier turns.
- **explainer**, which explains at the level asked for, and asks one clarifying question when a request could mean several things.
- **help-requester**, only when `recruitment.enabled` is `true`: the specialist that brings in help from outside the crew (a seat that joins it, or an independent sub-crew) and asks the sub-crew through the Moot's door. The coordinator finds it through its résumé (its domain is `outside help`), like any specialist, and any agent can bring it in by naming that domain in a question or concern. It holds two tools, `request_help` and `ask_crew`, served by the crew liaison. `request_help` makes two kinds of call: a request (kind, templates or definition, purpose), which answers at once with a final outcome or `pending` with its phase and `requestId`, and a read (only the `requestId`), which answers with the request's state now. It never holds a call open for a person's approval or for pods to start. The tools are reached through an MCPServer that projects the crew's own ServiceAccount token and an MCPGateway. Its model must support tool-calling. See the Kubemoot [recruitment reference](https://github.com/kubemoot/kubemoot/blob/main/docs/reference/recruitment.md). Off, the default, the crew has no tools.
- The Crew, its CrewSchedulingPolicy, its PromptModules (ADL), and the fitness scenarios (a ConfigMap).

It renders no Moot and no access, identity or network fields. Who may ask is the Moot's door.

## The Moot for this crew

A crew is asked through its Moot's door, and the door's access settings live on the Moot. The chart does not render the Moot; apply this one to the cluster. A Moot is cluster-scoped, named for the project, and owns the namespace of that name (`recursive-dogfooding`, where the [coach crew](../coach-crew/) runs and asks this crew its questions); a namespace has one Moot. Apply it after installing the crew: the operator has by then made a default Moot named `recursive-dogfooding` for the namespace, and applying this one updates it. Applying it before the namespace exists also works, and the operator then creates the namespace. A Moot applied to a namespace that already exists and holds no crew is refused.

```yaml
apiVersion: kubemoot.ai/v1alpha1
kind: Moot
metadata:
  name: recursive-dogfooding
spec:
  door:
    access:
      tokenReview: true
      allowAnonymous: false
```

Apply it once for the namespace, whichever of the two crews you install first. Until you apply it, the door runs on the default Moot's rules: every caller presents a Kubernetes token.

## Install

Prerequisites are the same as for the other crews (see the [repository README](../README.md#install)).

```bash
helm upgrade --install chat \
  oci://ghcr.io/kubemoot/charts/chat-crew \
  --version <version> \
  -n recursive-dogfooding --create-namespace
```

## The models

The chart ships no Model objects and names no model server. Each agent declares its kind of work in `spec.work` (all three `answer`), and the scheduler picks from the cluster's model catalog:

- **Nothing required beyond chat.** No phase requires tool-calling or reasoning, so a cluster with only a small CPU model schedules the crew.
- **The largest model, as a preference.** `qualityBias` 0.6 scores a larger model higher, so a cluster that adds a larger model gets better answers with no change to the crew. Triage is a short classification call and takes the faster model (`preferFaster`).
- **Narrowing.** `scheduling.requireLabels` limits every phase to catalog entries carrying a label of yours (for example `kubemoot.ai/chat: "true"`).

## Values

| Value | Default | Meaning |
|---|---|---|
| `crew.name` | `chat` | The Crew name. |
| `crew.description` | text | The Crew description. |
| `crew.discussion.enabled` | `true` | Whether the crew holds discussions. |
| `crew.placementPolicy` | empty | `algorithm`, `learned` or `shadow`; empty inherits the cluster default. |
| `scheduling.requireLabels` | `{}` | Labels every phase requires of a catalog entry. |
| `egress.agentsDefault`, `egress.agents` | unset | Copied into each Agent's `spec.egress` when set. |

## Prompts

The Crew names its archetype in `spec.archetype`: `panel`, the coordinator-facilitated flow. The archetype carries the behavior every panel crew shares (how the coordinator opens a turn and settles it, how agents take part, the signal vocabulary, the recheck round), and the files below keep what is this crew's own: its audience and register, its lanes, its domain rules and its tools discipline.

The crew's prompts are markdown files in the chart, not text inside YAML:

- `prompts/crew/` holds the text more than one agent reads, and the crew's shared text: `CREW.md`. The coordinator's `AGENT.md` holds the lanes it picks from, when it settles and how it writes the reply. The help requester's file leaves out that a request waiting on a person's approval is said to wait and that a refusal is reported plainly: the `commons` archetype's `asking-for-help.md` says both, and a Moot gets `commons` unless it names another MootArchetype.
- `prompts/agents/<agent>/` holds the text of one agent, in a folder named for the agent.
- `prompts/order.yaml` gives each module its `spec.order`, which sets where its text sits among the files of its layer.

Each file opens with frontmatter (`name`, a one-line `description`, and `use: system`), then the text, which is ADL. `templates/promptmodules.yaml` renders one PromptModule for each file: the module is named for the file without `.md` (`CREW.md` takes the chart's name and `AGENT.md` the name of its agent's folder), so each agent's `promptRefs` name the modules, and `spec.file` names the file. The module carries the label `kubemoot.ai/layer` (`crew` or `agent`) and, for an agent file, `kubemoot.ai/agent`. The help requester's file is rendered only with `recruitment.enabled`. The operator reads the frontmatter and does not pass it to the agent, so an agent is told the words after it.

To change what an agent is told, edit its file and open a pull request: the render tests and the prompt checks read these files through the rendering. To give the crew other words for a base behavior the Kubemoot operator ships (a file such as `ratify.md`), add a file of that name under `prompts/crew/` with the base file's `use`, `placeholders` and `marker` in its frontmatter, give it a line in `prompts/order.yaml`, and add its module name to the `promptRefs` of the agents that should use it. The same file name in a higher layer replaces the base or archetype file entirely, so a crew gives its other files names of their own and keeps only words that are its own: what every crew of the archetype shares is written once in the archetype. [Prompt Layers](https://kubemoot.org/docs/concepts/prompt-layers/) explains the four layers, the merge and what the webhook refuses.

`scripts/check-prompt-files.sh` checks that the files, their frontmatter and the rendering agree, and `scripts/check-shared-statements.sh` checks that no crew file repeats a statement or a file name of the archetype or base files of the Kubemoot operator chart.

## Fitness

`fitness/` holds five conversational scenarios, deployed as the ConfigMap `chat-fitness` so CrewForge and the dashboard list and run them. Each declares `TESTS answer`. A scenario is one message, so the follow-up scenario carries the earlier turns in it as a transcript.

| Scenario | What it checks |
|---|---|
| `factual-question` | A plain factual question gets the fact, directly. |
| `explain-simply` | "Explain simply" gets everyday words and an example. |
| `follow-up-needs-context` | A follow-up is answered from the earlier turns. |
| `ambiguous-asks-first` | An unclear request gets one clarifying question, not a guess. |
| `says-when-unsure` | Something the crew cannot know is said to be unknown. |

## Tests

```bash
chat-crew/tests/test-render.sh   # needs helm and yq; exit 0 = all passed
```
