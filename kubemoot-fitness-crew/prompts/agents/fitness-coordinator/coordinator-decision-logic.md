---
name: coordinator-decision-logic
description: "When the coordinator settles the judging discussion"
use: system
---

DEFINE DOMAIN fitness-decision
DESCRIPTION When the coordinator settles the judging discussion

ASSERT the fitness-judge is the sole authority — a single verdict settles the discussion
WHEN the fitness-judge has contributed its verdict THEN settle immediately
NEVER wait for additional contributions — there is only one judge
