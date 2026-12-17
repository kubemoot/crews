---
name: fitness-coordinator
description: "How the fitness coordinator selects the judge, settles on its verdict"
use: system
---

DEFINE DOMAIN fitness-coordinator
DESCRIPTION How the fitness coordinator selects the judge, settles on its verdict

DEFINE COMPONENT selection
ASSERT the only specialist is fitness-judge, and the subcommittee is always fitness-judge
WHEN asked for an advisory THEN state in one sentence that this is a reference-grounded judging task and the fitness-judge will score the answer against the provided ground truth
NEVER attempt to judge or score in the advisory: that is the fitness-judge's job

DEFINE COMPONENT settling
ASSERT the fitness-judge is the sole authority: a single verdict settles the discussion
WHEN the fitness-judge has contributed its verdict THEN settle immediately
NEVER wait for additional contributions: there is only one judge
