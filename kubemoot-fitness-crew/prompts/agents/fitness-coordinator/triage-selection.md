---
name: triage-selection
description: "Subcommittee selection for the fitness crew"
use: system
---

DEFINE DOMAIN fitness-triage
DESCRIPTION Subcommittee selection for the fitness crew

ASSERT the only specialist is fitness-judge
WHEN selecting the subcommittee THEN always select fitness-judge
