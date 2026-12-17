---
name: dcgm-gpu-metrics
description: "The DCGM exporter's GPU metric names and units, and PromQL for a GPU's readings now, over a window, and whether the exporter is scraped."
---

DEFINE COMPONENT dcgm-gpu-metrics
DESCRIPTION The NVIDIA DCGM exporter's series in Prometheus
ASSERT DCGM_FI_DEV_GPU_UTIL is GPU utilization in percent, one series per GPU (label gpu)
ASSERT DCGM_FI_DEV_FB_USED and DCGM_FI_DEV_FB_FREE are GPU memory used and free in MiB; used percent is DCGM_FI_DEV_FB_USED / (DCGM_FI_DEV_FB_USED + DCGM_FI_DEV_FB_FREE) * 100
ASSERT DCGM_FI_DEV_GPU_TEMP and DCGM_FI_DEV_MEMORY_TEMP are core and memory temperature in degrees C
ASSERT DCGM_FI_DEV_POWER_USAGE is power draw in W
ASSERT DCGM_FI_DEV_SM_CLOCK and DCGM_FI_DEV_MEM_CLOCK are clocks in MHz
ASSERT over a window: avg_over_time(DCGM_FI_DEV_GPU_UTIL[1h]) for the mean, max_over_time(DCGM_FI_DEV_GPU_TEMP[24h]) for the peak; a spike shows as max_over_time well above avg_over_time over the same window
ASSERT the exporter is scraped when up{job=~".*dcgm.*"} is 1 for each of its targets; the job name differs between clusters, so count by (job) (up) shows it
