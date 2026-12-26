<!-- release: 0.54.0 -->
Safe by default, runs anywhere. Two crews are new. These highlights cover all the crew charts published together.

### Breaking changes

- Every crew needs this Kubemoot release, operator and CRDs. Upgrade Kubemoot first, then the crews.
- Each crew runs on the `panel` archetype and names its scheduling policy in `Crew.spec.schedulingPolicyRef`.
- Homelab Pilot: the values `crew.archetype` and `discussion.signalTool.archetypes` are gone. Take them out of your values files.
- Homelab Pilot grants the operator, and the gateway when discovery names the crew, the right to ask it. If you install with `rbac.render` split into `cluster` and `namespaced` releases, upgrade the `cluster` release too. If your operator is not `kubemoot-operator` in `kubemoot-system`, set `askers.operator.namespace` and `askers.operator.serviceAccount`.
- Crew prompts are markdown files, one `PromptModule` each, and many modules have new names. Update anything of yours that names a crew's `PromptModule`.
- Homelab Pilot: set `mcpGateway.metaTools.discovery.crewRef` where you set `discovery.agentEndpoint`.

### New

- `homelab-shell-crew`: one shell agent that answers questions about a cluster by writing short read-only programs. Its README states two kinds of question it gets wrong on a 27B model: a condition on a field, and a ranking or sum from metrics.
- The shell crew may read every Kubemoot kind, so a value written inline in such an object is readable through the crew. Keep credentials in Secrets.
- `docs-review-crew`: an advisory reviewer that flags documentation passages that read as machine-written.
- Homelab Pilot has an optional agent that reads the cluster through a sandboxed shell.
- The shell reader takes your own programs from an image pinned by digest.
- The chat crew has an optional specialist that asks for help from outside the crew.
- Homelab Pilot and the shell crew take `crew.qualityBias` as a chart value.

### Fixed

- A coordinator reports what its agents found, and only that.
- An agent that agrees with a partial answer says what the answer leaves out.
- Workspace readers use their own crew's bucket, not a shared one.
- The O'guide search server registers when per-person access is on.
