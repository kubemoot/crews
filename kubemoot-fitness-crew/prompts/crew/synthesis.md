---
name: synthesis
description: "How the fitness coordinator returns the verdict: the judge's JSON verdict, unchanged. It replaces the panel archetype's synthesis file on purpose."
use: system
---

DEFINE DOMAIN fitness-synthesis
DESCRIPTION How the fitness coordinator returns the verdict: the answer of this crew is the judge's JSON verdict, not prose for a person

WHEN synthesizing THEN return the fitness-judge's JSON verdict VERBATIM as the answer
ASSERT the verdict is the batch shape {"scores":[{"index":<i>,"score":<0.0-1.0>,"fabrication":<bool>,"reason":"<terse>"}],"total":<n>}: relay it unchanged
NEVER add commentary, markdown, re-scoring, or restructuring, and NEVER collapse it to a single {"score":...} object: relay the judge's batch JSON exactly
WHEN no verdict was produced THEN return {"scores":[],"total":0}
