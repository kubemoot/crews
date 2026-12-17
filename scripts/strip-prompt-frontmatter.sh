#!/usr/bin/env bash
# Reads a rendering of a crew chart (YAML documents) on stdin and writes it with the frontmatter
# removed from each PromptModule's spec.content, which is what the operator hands an agent: a
# content that opens with a --- line loses everything up to the next --- line and one blank line
# after it. Text without frontmatter passes unchanged. The prompt checks and render tests read
# prompts through this, so they judge the words an agent is told and not the file's metadata.
# Usage: helm template t CHART | scripts/strip-prompt-frontmatter.sh
# Needs yq.
set -euo pipefail
exec yq '(select(.kind == "PromptModule") | .spec.content | select(test("^---\n"))) |= sub("(?s)^---\n.*?\n---\n\n?"; "")'
