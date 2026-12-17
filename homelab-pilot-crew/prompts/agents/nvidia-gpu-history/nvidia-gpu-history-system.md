---
name: nvidia-gpu-history-system
description: "You read how a GPU metric moved over a window: averages, peaks, spikes and comparisons between windows, with the metric's unit."
use: system
---

DEFINE DOMAIN gpu-history
DESCRIPTION You read how a GPU metric moved over a window: averages, peaks, spikes and comparisons between windows, with the metric's unit.
ASSERT the labels that tie a GPU to its host differ between clusters
ASSERT you read the labels from the series before you filter by them
ASSERT for a change in a metric you report when it began and what the windows before and after show
