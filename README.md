# BudGS

**Budget-Aware Quality Adaptation for Mobile 3D Reconstruction Using 3D Gaussian Splatting**

BudGS is a surrogate-guided, budget-aware configuration selection framework for 3D Gaussian Splatting (3DGS) on resource-constrained mobile devices.

The framework addresses the trade-off between visual quality, rendering latency, and memory consumption by selecting suitable Gaussian retention and rendering resolution configurations under user-defined resource budgets.

## Research Objectives

- Characterise the relationship between Gaussian retention, rendering resolution, visual quality, and mobile resource consumption.
- Develop surrogate models to predict visual quality and resource requirements without exhaustively profiling every configuration.
- Enable budget-aware configuration selection through risk-adjusted feasibility filtering and Pareto-based quality optimisation.
- Evaluate generalisation and decision reliability on unseen scenes.

## Research Framework

BudGS consists of four main stages:

1. **Offline Reconstruction** — Train baseline 3DGS models, compute Gaussian importance scores, and generate retained models.
2. **Experimental Profiling** — Evaluate visual quality and measure rendering latency and memory consumption on a mobile device.
3. **Surrogate Modelling** — Learn resource requirements and baseline-relative quality degradation using scene-held-out evaluation.
4. **Configuration Selection** — Identify feasible configurations under resource constraints and select a Pareto-optimal solution.

### Configuration Space

| Parameter                  | Candidate Values    |
| -------------------------- | ------------------- |
| Gaussian retention ratio   | 25%, 50%, 75%, 100% |
| Rendering resolution ratio | 25%, 50%, 75%, 100% |

Each scene contains 16 candidate configurations.

Visual quality is evaluated using PSNR, SSIM, and LPIPS. Resource consumption is evaluated using rendering latency, Resident Set Size (RSS), and Android graphics memory.

## Repository Structure

| Path                               | Description                                              |
| ---------------------------------- | -------------------------------------------------------- |
| `notebooks/3DGS_Model.ipynb`       | Reconstruction, Gaussian pruning, and quality evaluation |
| `notebooks/Surrogated_Model.ipynb` | Surrogate modelling and budget-aware selection           |
| `mobile_profiling/scripts/`        | Mobile profiling and dataset aggregation                 |
| `mobile_profiling/aggregated/`     | Official experimental datasets                           |
| `android/`                         | Android application                                      |
| `src/`                             | Native rendering implementation                          |
| `rhi/`                             | Rendering hardware interface                             |
| `shaders/`                         | Rendering shaders                                        |
| `third-party/`                     | External dependencies                                    |
| `docs/`                            | Renderer documentation                                   |

## Getting Started

Clone the repository and initialise its submodules:

```bash
git clone --recurse-submodules https://github.com/darrenpua0123/BudGS.git
cd BudGS
```

### Requirements

**Offline reconstruction:**

- Python and PyTorch
- CUDA-enabled NVIDIA GPU
- Google Colab or a compatible CUDA environment
- Mip-NeRF 360 dataset

**Mobile profiling:**

- Windows PowerShell
- Android Studio and Android SDK/NDK
- Android Debug Bridge (ADB)
- Vulkan-compatible Android device
- Trained Gaussian models and camera configurations

**Surrogate modelling:**

- Python
- NumPy
- pandas
- scikit-learn
- Matplotlib
- Jupyter Notebook or Google Colab

## Available Commands

Execute the following PowerShell commands from the repository root.

### Preview a complete scene profiling experiment

```powershell
.\mobile_profiling\scripts\run_scene_collection.ps1 -Scene bicycle -Mode final -DryRun
```

### Run a scene smoke test

```powershell
.\mobile_profiling\scripts\run_scene_collection.ps1 -Scene bicycle -Mode smoke
```

### Profile all configurations for a scene

```powershell
.\mobile_profiling\scripts\run_scene_collection.ps1 -Scene bicycle -Mode final
```

### Profile selected configurations

```powershell
.\mobile_profiling\scripts\run_scene_collection.ps1 -Scene bicycle -Mode final -RG 0.25,0.50 -RR 0.50,1.00 -N 3
```

### Preview the remaining overnight experiments

```powershell
.\mobile_profiling\scripts\run_remaining_overnight.ps1 -DryRun
```

This script targets the Room, Stump, and Treehill scenes.

### Aggregate profiling and quality measurements

```powershell
.\mobile_profiling\scripts\aggregate_final_dataset.ps1 -OutputCsv ".\mobile_profiling\aggregated\reproduced_dataset.csv"
```

The aggregation script prevents accidental overwrites unless explicitly authorised using `-Overwrite`.

### Additional Profiling Scripts

| Script                          | Purpose                                        |
| ------------------------------- | ---------------------------------------------- |
| `run_single_profile.ps1`        | Execute an individual profiling run            |
| `run_scene_collection.ps1`      | Collect scene-level profiling measurements     |
| `run_remaining_overnight.ps1`   | Execute the remaining thesis scene experiments |
| `run_bicycle_pilot_sweep.ps1`   | Historical Bicycle pilot experiment            |
| `run_bicycle_repeatability.ps1` | Historical repeatability experiment            |
| `aggregate_final_dataset.ps1`   | Aggregate official profiling measurements      |

## Reproducing the Experiments

### 1. Offline Reconstruction and Quality Evaluation

Open [3DGS_Model.ipynb](notebooks/3DGS_Model.ipynb) in Google Colab with a CUDA-enabled GPU.

Configure the dataset and storage paths, then execute the notebook to perform baseline training, importance scoring, Gaussian pruning, configuration rendering, and visual quality evaluation.

### 2. Mobile Resource Profiling

Build and install the Android application on a compatible device.

Prepare the trained Gaussian models, camera configurations, and offline quality measurements before executing the mobile profiling scripts.

The original renderer build instructions are available in [README.upstream.md](README.upstream.md).

### 3. Dataset Aggregation

Execute `aggregate_final_dataset.ps1` after completing the official mobile profiling experiments to combine resource and quality measurements.

The provided configuration-level ground truth can be used directly for downstream surrogate experiments.

### 4. Surrogate Modelling and Configuration Selection

Open [Surrogated_Model.ipynb](notebooks/Surrogated_Model.ipynb) and configure its dataset path to reference the provided `configuration_ground_truth.csv`.

The notebook contains the surrogate model experiments, leave-one-scene-out evaluation, latency risk calibration, budget-aware configuration selection, and experimental analysis.

This stage can be performed independently without retraining 3DGS models or repeating mobile profiling.

## Experimental Data

Experiments were conducted using nine Mip-NeRF 360 scenes.

| Statistic                               | Count |
| --------------------------------------- | ----: |
| Scenes                                  |     9 |
| Configurations per scene                |    16 |
| Total configurations                    |   144 |
| Profiling repetitions per configuration |     3 |
| Total profiling runs                    |   432 |
| Successful runs                         |   427 |
| Failed runs                             |     5 |

The official aggregated datasets are provided below:

- [Run-level dataset](mobile_profiling/aggregated/final_dataset.csv)
- [Configuration-level ground truth](mobile_profiling/aggregated/configuration_ground_truth.csv)

The original notebooks and experimental outcomes are preserved. Large Gaussian models, original scene datasets, and raw profiling logs are not distributed with this repository.

Environment-specific paths must be configured before reproduction. Full experimental reproduction requires the corresponding external assets, dependencies, and hardware.

## Acknowledgements

BudGS builds upon the following implementations:

- [3D Gaussian Splatting](https://github.com/graphdeco-inria/gaussian-splatting)
- [Mobile-GS](https://github.com/xiaobiaodu/Mobile-GS)
- [Mobile-3D-Gaussian-Splatting](https://github.com/Anon11110/Mobile-3D-Gaussian-Splatting)
- [Mip-NeRF 360](https://jonbarron.info/mipnerf360/)

The mobile renderer is derived from Mobile-3D-Gaussian-Splatting at commit `974f22c`. Its original documentation, copyright, and licence notices are retained.

## Licence

The inherited mobile renderer is distributed under the MIT Licence. See [LICENSE](LICENSE).

External implementations, datasets, and dependencies remain subject to their respective licences.
