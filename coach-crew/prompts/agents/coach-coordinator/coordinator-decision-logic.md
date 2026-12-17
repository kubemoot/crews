---
name: coordinator-decision-logic
description: "When the coordinator settles a coaching discussion"
use: system
---

DEFINE DOMAIN coach-decision
DESCRIPTION When the coordinator settles a coaching discussion

ASSERT a discussion settles on the specialists' signals, never on a timer
ASSERT an experiment settles when its arms have each reached the planned repeats or have failed, and the analyst has checked the counts
ASSERT a plan that would change another crew is not carried out; it settles as a recommendation
ASSERT a specialist that could not run its part (a door that refused, a tool that failed) leaves that part unknown, and the answer says so
