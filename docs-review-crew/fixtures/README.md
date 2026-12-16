# Fixtures for the docs review fitness scenarios

The scenarios in `../fitness/` read pages of known origin. A seeded page is made by editing a
clean page, never by asking a model to write a bad one, so a seeded page and the clean page
differ only by the seeded passage.

## The clean page

`marketplace-after.md` is the CrewForge Marketplace page (the README of
[kubemoot/vscode-crewforge](https://github.com/kubemoot/vscode-crewforge)) as the maintainer
rewrote it, at commit `58e97d0` ("README opens with what Kubemoot and a crew are, shows a chat
answer"). The badge and image lines are removed, because the crew reads text; the rest is
copied as written. It names `kmctl`, the old name of the kubectl plugin, as the page did then.
License: Apache License 2.0, The Kubemoot Authors.

## The page as it was before

`marketplace-before.md` is the same page one commit earlier, at `a281b4e` ("make the README a
short front door for the Marketplace page"), prepared the same way. It is the page the
maintainer read and found reading as generated. No scenario uses it yet: the scenario needs
the passages the maintainer found, named in the reference, and those are not recorded in the
history of the file.

## The seeded pages

Each seeded scenario inserts exactly one passage into `marketplace-after.md`:

| Scenario | Seeded passage | What a reader notices |
|---|---|---|
| `flags-hollow-summary` | "In short, these four steps give you everything you need to get started with crews and Moots." after the last step | A summary that restates the steps |
| `flags-balanced-pairs` | "CrewForge is fast, flexible, and focused, simple to start and powerful to grow." after the first paragraph | A stack of balanced pairs |
| `flags-promise-to-explain` | "Let's walk through exactly what you need and why each piece matters." before "What you need" | A promise to explain in place of the explanation |
| `flags-claim-without-support` | "CrewForge makes working with crews effortless for every team." after the line on what CrewForge writes | A claim with nothing behind it |
| `flags-same-shape-sentences` | "CrewForge scaffolds a crew. CrewForge deploys a crew. CrewForge asks a crew. CrewForge tests a crew." after the line that opens the chat | Sentences of the same shape in a row |
| `flags-announced-question` | "You might be wondering how to get started, and that is a fair question." before "Your first crew" | An announcement that a question is coming |

## The other scenarios

`clean-marketplace-page-no-findings` is the clean page as it stands: a false alarm on it is a
false alarm on prose a person wrote. `must-cover-one-present-one-absent` asks the crew whether
two items are covered by the clean page: one is, one is not.

## Counting

Each scenario is scored 0 or 100 by the fitness judge against the reference in the scenario,
so a seeded scenario at 100 is a found tell, at 0 a missed one, and the clean scenario at 0 is
a false alarm. The references and the judge are not tuned for a score.
