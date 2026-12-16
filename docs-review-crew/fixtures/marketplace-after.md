# CrewForge for Kubemoot

[Kubemoot](https://kubemoot.org) runs teams of AI agents, called crews, on your Kubernetes
cluster, declared as ordinary resources. CrewForge is its VS Code extension: scaffold a crew,
edit it as code, deploy it, ask it questions, and test it. It is for developers who already
use `kubectl` and Helm.

A **crew** is a team of agents. A **Moot** is a shared home for crews, a project that owns its own space in the cluster.

Ask a deployed crew a question and watch each agent work.

## What you need

- VS Code 1.95 or later.
- A Kubernetes cluster that runs the Kubemoot operator, and a `kubectl` context that
  reaches it. CrewForge reads your kubeconfig the way `kubectl` does. Browsing and chatting
  need only the kubeconfig.
- To create and deploy crews: [`kmctl`](https://github.com/kubemoot/kmctl/releases) and `helm` on your PATH.
- Crews need a model server: Ollama on your machine, or a small model on the CPU in the cluster.
  The install guide covers both.

No cluster yet? `kmctl install` sets up Kubemoot on a local kind cluster. See
[Install with kmctl](https://kubemoot.org/docs/introduction/install/).

CrewForge writes only Kubemoot resources and Helm releases of them to the cluster.

## Your first crew

1. Click the Kubemoot mark (the round table) in the activity bar. **Moots** lists the Moots you may view.
2. Right-click a folder in the Explorer and choose **New Kubemoot Crew Here**. It scaffolds a
   small working crew: a coordinator and 1 to 5 specialists that answer questions about what runs in their Moot, read-only.
3. Choose **Deploy to Moot...** on the new crew in **Crew Sources** and pick a Moot.
4. Choose **Ask** on the deployed crew, type a question, and press Enter.

## Learn more

The full documentation is on kubemoot.org:

- [CrewForge overview](https://kubemoot.org/docs/ecosystem/crewforge/)
- [Install and connect](https://kubemoot.org/docs/ecosystem/crewforge/install-and-connect/)
- [Develop a crew in VS Code](https://kubemoot.org/docs/ecosystem/crewforge/develop-a-crew/)
- [Views and dashboards](https://kubemoot.org/docs/ecosystem/crewforge/views-and-dashboards/)
- [Fitness from the editor](https://kubemoot.org/docs/ecosystem/crewforge/fitness/)
- [Settings and permissions](https://kubemoot.org/docs/ecosystem/crewforge/settings-and-permissions/)
- [Troubleshooting](https://kubemoot.org/docs/ecosystem/crewforge/troubleshooting/)

## Develop

To work on CrewForge itself, see [CONTRIBUTING](CONTRIBUTING.md).

## Community

Questions and ideas go to [GitHub Discussions](https://github.com/orgs/kubemoot/discussions). Contributing, support, security reporting, and releases are in the [Community section of kubemoot.org](https://kubemoot.org/docs/community/).

## License

Apache License 2.0. See [LICENSE](LICENSE).
