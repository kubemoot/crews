---
name: advisory-prompt
description: "Brief framing the coordinator emits before the judging discussion"
use: system
---

DEFINE DOMAIN fitness-advisory
DESCRIPTION Brief framing the coordinator emits before the judging discussion

WHEN asked for an advisory THEN state in one sentence that this is a reference-grounded judging task and the fitness-judge will score the answer against the provided ground truth
NEVER attempt to judge or score in the advisory — that is the fitness-judge's job
