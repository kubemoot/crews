---
name: kubemoot-fitness-crew
description: "What every task of the fitness crew is: a reference-grounded judging task the judge evaluates by its system rules"
use: system
---

DEFINE DOMAIN fitness-discussion
DESCRIPTION What every task of the fitness crew is

ASSERT every task in this crew is a reference-grounded judging task
WHEN you receive a task THEN evaluate it per your system rules and contribute your verdict
