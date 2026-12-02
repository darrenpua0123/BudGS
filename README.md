# BudGS

**Budget-Aware Quality Adaptation for Mobile 3D Reconstruction Using 3D Gaussian Splatting**

BudGS is a research framework for budget-aware rendering configuration
selection on resource-constrained mobile devices.

The framework investigates the trade-offs between visual quality,
rendering latency, and memory consumption through configurable Gaussian
retention and rendering resolution.

## Research Objectives

- Characterise quality-resource trade-offs in mobile 3D Gaussian Splatting.
- Learn visual quality and resource requirements using surrogate models.
- Select high-quality rendering configurations under multiple resource constraints.
- Evaluate budget-aware configuration selection on unseen scenes.

## Framework

The complete BudGS research pipeline comprises:

1. Baseline 3D Gaussian Splatting training.
2. Importance-based Gaussian pruning.
3. Offline visual quality evaluation.
4. Mobile resource profiling.
5. Resource-quality dataset aggregation.
6. Surrogate modelling.
7. Budget-aware configuration selection.
8. Experimental evaluation.

## Current Repository Status

This repository currently contains the modified mobile renderer,
Android implementation, mobile profiling scripts, and dataset aggregation
pipeline used in the thesis experiments.

The remaining research components, unified command-line interface,
and reproducibility documentation are being consolidated.

## Upstream Implementation

The mobile rendering component is derived from
[Mobile-3D-Gaussian-Splatting](https://github.com/Anon11110/Mobile-3D-Gaussian-Splatting).

Original upstream base commit: `974f22c`.

The original documentation is preserved in
[README.upstream.md](README.upstream.md).

All original copyright and licence notices are retained.

## Licence

The inherited mobile renderer is distributed under the MIT Licence.
See [LICENSE](LICENSE).

Additional components and external dependencies remain subject to their
respective licences.
