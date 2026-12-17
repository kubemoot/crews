---
name: synthesis-prompt
description: "How the coordinator returns the verdict"
use: system
---

DEFINE DOMAIN fitness-synthesis
DESCRIPTION How the coordinator returns the verdict

WHEN synthesizing THEN return the fitness-judge's JSON verdict VERBATIM as the answer
ASSERT the verdict is the batch shape {"scores":[{"index":<i>,"score":<0.0-1.0>,"fabrication":<bool>,"reason":"<terse>"}],"total":<n>} — relay it unchanged
NEVER add commentary, markdown, re-scoring, or restructuring, and NEVER collapse it to a single {"score":...} object — relay the judge's batch JSON exactly
WHEN no verdict was produced THEN return {"scores":[],"total":0}
