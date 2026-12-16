# CrewForge for Kubemoot

CrewForge is a VS Code extension for building and running [Kubemoot](https://kubemoot.org)
crews: create a crew, edit it as code, deploy it, ask it a question, and run its fitness
scenarios without leaving the editor.

## What you need

- VS Code 1.95 or later.
- A Kubernetes cluster that runs the Kubemoot operator, and a `kubectl` context that
  reaches it. CrewForge reads your kubeconfig the way `kubectl` does.
- To create and deploy crews: [`kmctl`](https://github.com/kubemoot/kmctl/releases) and `helm` on your PATH.

## Your first crew

1. Click the Kubemoot mark (the round table) in the activity bar. **Moots** lists the Moots you may view.
2. Right-click a folder in the Explorer and choose **New Kubemoot Crew Here**. Then choose
   **Deploy to Moot...** on the new crew in **Crew Sources** and pick a Moot.
3. Choose **Ask** on the deployed crew, type a question, and press Enter.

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
