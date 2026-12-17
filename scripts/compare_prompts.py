#!/usr/bin/env python3
"""Prove that two renderings of a crew chart hand every agent the same prompt.

A rendering is read as the operator reads it: each PromptModule's content loses its frontmatter
(a file that opens with a --- line, up to the next --- line, and one blank line after it), and an
agent's system prompt is its promptRefs modules sorted by layer (base, moot, crew, agent), then
spec.order, then module name. The two renderings must agree on that text for every agent, on
every module (name, order, text) whether an agent loads it or not, and on every Skill.

Usage: scripts/compare_prompts.py BASE_CHART NEW_CHART [helm template args...]
Exit 0 = identical; 1 = a difference (printed as a diff on stderr); 2 = a chart did not render.
Needs helm and yq on PATH.
"""
import difflib
import json
import subprocess
import sys

FENCE = "---"
LAYER_RANK = {"base": 0, "moot": 1, "crew": 2, "agent": 3}
LAYER_LABEL = "kubemoot.ai/layer"
AGENT_LABEL = "kubemoot.ai/agent"
AGENTS, MODULES, SKILLS, ORDER, TEXT = "agents", "modules", "skills", "order", "text"


def strip_frontmatter(content):
    """The text the operator hands an agent: content without its frontmatter."""
    opened = FENCE + "\n"
    if not content.startswith(opened):
        return content
    rest = content[len(opened):]
    closing = "\n" + FENCE + "\n"
    if rest.startswith(opened):
        body = rest[len(opened):]
    elif closing in rest:
        body = rest.split(closing, 1)[1]
    elif rest == FENCE or rest.endswith("\n" + FENCE):
        body = ""
    else:
        raise ValueError("frontmatter opens and never closes")
    return body.removeprefix("\n")


def render(chart, helm_args):
    """The documents of one rendering, as parsed JSON."""
    helm = subprocess.run(["helm", "template", "t", chart, "-n", "x", *helm_args],
                          capture_output=True, text=True, check=False)
    if helm.returncode != 0:
        raise RuntimeError("helm template " + chart + " failed: " + helm.stderr.strip())
    yq = subprocess.run(["yq", "-N", "-o=json", "-I=0", "."], input=helm.stdout,
                        capture_output=True, text=True, check=True)
    return [json.loads(line) for line in yq.stdout.splitlines() if line.strip()]


def layer_of(doc):
    return doc["metadata"].get("labels", {}).get(LAYER_LABEL, "crew")


def read(docs):
    """The agents' refs, the modules and the skills of a rendering."""
    out = {AGENTS: {}, MODULES: {}, SKILLS: {}}
    for d in docs:
        kind, name, spec = d.get("kind"), d["metadata"]["name"], d.get("spec", {})
        if kind == "Agent":
            out[AGENTS][name] = spec.get("promptRefs") or []
        elif kind == "PromptModule":
            out[MODULES][name] = {ORDER: spec.get("order", 100), "layer": layer_of(d),
                                    "agent": d["metadata"].get("labels", {}).get(AGENT_LABEL),
                                    TEXT: strip_frontmatter(spec["content"])}
        elif kind == "Skill":
            out[SKILLS][name] = {ORDER: spec.get("order", 100), "description": spec["description"],
                                  TEXT: spec["content"]}
    return out


def system_prompt(rendering, agent):
    """An agent's modules in the order the operator joins them: its promptRefs and the agent-layer
    modules whose label names it, by layer, then order, then name."""
    modules = rendering[MODULES]
    names = set(rendering[AGENTS].get(agent, []))
    names |= {n for n, m in modules.items() if m["layer"] == "agent" and m["agent"] == agent}
    chosen = sorted((LAYER_RANK[modules[n]["layer"]], modules[n][ORDER], n) for n in names)
    return [(n, modules[n][TEXT]) for _, _, n in chosen]


def misplaced(rendering):
    """Agent-layer modules loaded by an agent other than the one their label names."""
    found = []
    for agent, refs in rendering[AGENTS].items():
        for ref in refs:
            owner = rendering[MODULES][ref]["agent"]
            if owner is not None and owner != agent:
                found.append(f"module {ref} is labelled for agent {owner} and loaded by {agent}")
    return found


def as_lines(value):
    return json.dumps(value, indent=1, sort_keys=True, ensure_ascii=False).split("\n")


def section(title, left, right):
    if left == right:
        return []
    return ["--- " + title] + list(difflib.unified_diff(as_lines(left), as_lines(right), "base", "new", lineterm=""))


def ordered_texts(rendering):
    """Each module's order and text, by name."""
    return {n: {ORDER: m[ORDER], TEXT: m[TEXT]} for n, m in rendering[MODULES].items()}


def compare(base, new):
    """The differences between two readings; empty when every agent's prompt is the same."""
    diffs = []
    for agent in sorted(set(base[AGENTS]) | set(new[AGENTS])):
        left, right = system_prompt(base, agent), system_prompt(new, agent)
        diffs += section("agent " + agent, left, right)
    diffs += section("modules", ordered_texts(base), ordered_texts(new))
    diffs += section("skills", base[SKILLS], new[SKILLS])
    return diffs + misplaced(new)


def main(argv):
    if len(argv) < 3:
        print(__doc__, file=sys.stderr)
        return 2
    try:
        base, new = read(render(argv[1], argv[3:])), read(render(argv[2], argv[3:]))
    except (RuntimeError, ValueError) as err:
        print(err, file=sys.stderr)
        return 2
    diffs = compare(base, new)
    if diffs:
        print("\n".join(diffs), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
