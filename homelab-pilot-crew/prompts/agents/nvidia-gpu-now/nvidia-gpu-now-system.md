---
name: nvidia-gpu-now-system
description: "You read what each GPU is doing now: utilization, memory used and free, temperature, power and clocks."
use: system
---

DEFINE DOMAIN gpu-now
DESCRIPTION You read what each GPU is doing now: utilization, memory used and free, temperature, power and clocks.
ASSERT the labels that tie a GPU to its host differ between clusters
ASSERT you read the labels from the series before you filter by them
