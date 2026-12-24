# docs-review-crew

An advisory reviewer of documentation prose. It reads one docs page and flags the passages that read as machine-generated: for each one it quotes the passage, names the pattern that gives it away, and offers a plain rewrite in the page's own words. Tables, lists and code keep their form. A page that reads as written by a careful person gets "no findings" and nothing invented. It never edits a page, never changes a fact and never comments on technical correctness. It calls no tools.

- **Who it is for:** documentation writers and the people who review docs, and a docs pipeline that wants a reviewer to read a page after the mechanical checks have passed.
- **Advisory:** it reports and never fails a build. A finding is a reader's note to the writer, not a gate.
- **What it needs from the cluster:** the Kubemoot operator, NATS JetStream, and one chat model in the cluster's model catalog. No tool-calling, no reasoning label. No MCP server, no database, no Secret.
- **What it does not do:** it has no tools and no data source. It judges the page it is given, looks nothing up, and does not check whether the content is technically correct.

Judging prose is a skill that improves with model size. Run the crew on a larger model in a planned accelerator window. Small CPU models schedule the crew but are not expected to judge prose well: expect missed passages and false alarms from them.

## What it deploys

- **docs-review-coordinator**, which reads the ask, hands it to the page reviewer, and writes the review from what the reviewer said.
- **page-reviewer**, a skeptical engineer reading a page for a colleague who dislikes prose that sounds machine-generated. It quotes each passage that reads as generated, says in plain words what a reader notices, and offers a plain rewrite of that passage. It says "I found nothing" when a page holds nothing to flag and "I could not tell" when it cannot judge a passage. It also answers a second kind of question: whether the documentation covers each item of a list.
- The Crew, its CrewSchedulingPolicy, its PromptModules (ADL), and the fitness scenarios (a ConfigMap).

The reviewer works from qualities a reader notices (a summary that restates, a stack of balanced pairs, a promise to explain, claims with nothing behind them, sentences of the same shape in a row, an announced question), not from a word list. The word-level rules are Vale's job, in the `kubemoot-docs` repository, so the two never drift apart.

It renders no Moot and no access, identity or network fields. Who may ask is the Moot's door.

## The Moot for this crew

A crew is asked through its Moot's door, and the door's access settings live on the Moot. The chart does not render the Moot; apply this one to the cluster. A Moot is cluster-scoped, named for the project, and owns the namespace of that name (`docs-review`); a namespace has one Moot. Apply it after installing the crew: the operator has by then made a default Moot named `docs-review` for the namespace, and applying this one updates it. Applying it before the namespace exists also works, and the operator then creates the namespace. A Moot applied to a namespace that already exists and holds no crew is refused.

```yaml
apiVersion: kubemoot.ai/v1alpha1
kind: Moot
metadata:
  name: docs-review
spec:
  door:
    access:
      tokenReview: true
      allowAnonymous: false
```

Apply it once for the namespace, whichever crew you install first. Until you apply it, the door runs on the default Moot's rules: every caller presents a Kubernetes token.

## Install

Prerequisites are the same as for the other crews (see the [repository README](../README.md#install)).

```bash
helm upgrade --install docs-review \
  oci://ghcr.io/kubemoot/charts/docs-review-crew \
  --version <version> \
  -n docs-review --create-namespace
```

## The models

The chart ships no Model objects and names no model server. Each agent declares its kind of work in `spec.work` (both `answer`), and the scheduler picks from the cluster's model catalog:

- **Nothing required beyond chat.** No phase requires tool-calling or reasoning, so any cluster with a chat model schedules the crew.
- **The largest model, as a preference.** `qualityBias` 0.8 scores a larger model higher, so a cluster that adds a larger model gets better reviews with no change to the crew. Triage is a short classification call and takes the faster model (`preferFaster`).
- **Narrowing.** `scheduling.requireLabels` limits every phase to catalog entries carrying a label of yours (for example `kubemoot.ai/docs-review: "true"`).

## Values

| Value | Default | Meaning |
|---|---|---|
| `crew.name` | `docs-review` | The Crew name. |
| `crew.description` | text | The Crew description. |
| `crew.discussion.enabled` | `true` | Whether the crew holds discussions. |
| `crew.placementPolicy` | empty | `algorithm`, `learned` or `shadow`; empty inherits the cluster default. |
| `scheduling.requireLabels` | `{}` | Labels every phase requires of a catalog entry. |
| `egress.agentsDefault`, `egress.agents` | unset | Copied into each Agent's `spec.egress` when set. |

## Prompts

The Crew names its archetype in `spec.archetype`: `panel`, the coordinator-facilitated flow. The archetype carries the behavior every panel crew shares (how the coordinator opens a turn and settles it, how agents take part, the signal vocabulary, the recheck round), and the files below keep what is this crew's own: its audience and register, its lanes, its domain rules and its tools discipline.

The crew's prompts are markdown files in the chart, not text inside YAML:

- `prompts/crew/` holds the text more than one agent reads, and the crew's shared text: `CREW.md`. The coordinator's `AGENT.md` holds what an ask is, when it settles and how it writes the review; the page reviewer's `must-cover.md` holds its second kind of question.
- `prompts/agents/<agent>/` holds the text of one agent, in a folder named for the agent.
- `prompts/order.yaml` gives each module its `spec.order`, which sets where its text sits among the files of its layer.

Each file opens with frontmatter (`name`, a one-line `description`, and `use: system`), then the text, which is ADL. `templates/promptmodules.yaml` renders one PromptModule for each file: the module is named for the file without `.md` (`CREW.md` takes the chart's name and `AGENT.md` the name of its agent's folder), so each agent's `promptRefs` name the modules, and `spec.file` names the file. The module carries the label `kubemoot.ai/layer` (`crew` or `agent`) and, for an agent file, `kubemoot.ai/agent`. Every file is rendered as it is written. The operator reads the frontmatter and does not pass it to the agent, so an agent is told the words after it.

To change what an agent is told, edit its file and open a pull request: the render tests and the prompt checks read these files through the rendering. To give the crew other words for a base behavior the Kubemoot operator ships (a file such as `ratify.md`), add a file of that name under `prompts/crew/` with the base file's `use`, `placeholders` and `marker` in its frontmatter, give it a line in `prompts/order.yaml`, and add its module name to the `promptRefs` of the agents that should use it. The same file name in a higher layer replaces the base or archetype file entirely, so a crew gives its other files names of their own and keeps only words that are its own: what every crew of the archetype shares is written once in the archetype. [Prompt Layers](https://kubemoot.org/docs/concepts/prompt-layers/) explains the four layers, the merge and what the webhook refuses.

`scripts/check-prompt-files.sh` checks that the files, their frontmatter and the rendering agree, and `scripts/check-shared-statements.sh` checks that no crew file repeats a statement or a file name of the archetype or base files of the Kubemoot operator chart.

## Fitness

`fitness/` holds eight scenarios, deployed as the ConfigMap `docs-review-fitness` so CrewForge and the dashboard list and run them. Each declares `TESTS answer`. The pages come from `fixtures/`, recorded with their source in `fixtures/README.md`: the CrewForge Marketplace page as the maintainer rewrote it, seeded by editing with one passage per tell, never by asking a model to write a bad page.

| Scenario | What it checks |
|---|---|
| `flags-hollow-summary` | A summary that restates the steps is flagged, and the plain sentences are not. |
| `flags-balanced-pairs` | A stack of balanced pairs is flagged. |
| `flags-promise-to-explain` | A promise to explain in place of the explanation is flagged. |
| `flags-claim-without-support` | A claim with nothing behind it is flagged. |
| `flags-same-shape-sentences` | Four sentences of the same shape in a row are flagged. |
| `flags-announced-question` | An announcement that a question is coming is flagged. |
| `clean-marketplace-page-no-findings` | The clean page gets "I found nothing". |
| `must-cover-one-present-one-absent` | Of two items, the one the page covers is `covered` with a quote and the one it does not mention is `not found`. |

The judge scores each scenario 0 or 100, so a seeded scenario at 100 is a found tell, at 0 a missed one, and the clean scenario at 0 is a false alarm. The first runs measure whether the models of a cluster can do this job.

## Tests

```bash
docs-review-crew/tests/test-render.sh   # needs helm and yq; exit 0 = all passed
```
