param(
    [string]$OutputCsv = "",
    [switch]$Overwrite
)

$ErrorActionPreference = "Stop"

$Repo = Resolve-Path (Join-Path $PSScriptRoot "..\..")
$FinalRoot = Join-Path $Repo "mobile_profiling\final"
if ([string]::IsNullOrWhiteSpace($OutputCsv)) {
    $OutputCsv = Join-Path $Repo "mobile_profiling\aggregated\final_dataset.csv"
}

$OutputCsv = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputCsv)
$OutputDir = Split-Path -Parent $OutputCsv

if ((Test-Path -LiteralPath $OutputCsv) -and -not $Overwrite) {
    throw "Output already exists: $OutputCsv. Specify a different -OutputCsv or explicitly use -Overwrite."
}

$StageRoot = Join-Path $Repo "mobile_profiling\staging"

function Get-FailureClass {
    param(
        [string]$RunDir,
        [string]$Status
    )

    if ($Status -eq "ok") {
        return "none"
    }

    $ExitInfoPath = Join-Path $RunDir "exit_info.txt"
    $LogcatPath = Join-Path $RunDir "logcat_tail.txt"

    $ExitText = if (Test-Path $ExitInfoPath) {
        Get-Content $ExitInfoPath -Raw
    }
    else {
        ""
    }

    $LogText = if (Test-Path $LogcatPath) {
        Get-Content $LogcatPath -Raw
    }
    else {
        ""
    }

    # Native Vulkan submission failure.
    if (
        $LogText -match "Failed to submit command buffer" -or
        $LogText -match "VulkanDevice::SubmitCommandLists"
    ) {
        return "native_vulkan_submit"
    }

    # Android LMKD explicitly reclaimed this renderer process.
    if ($LogText -match "Reclaim 'com\.msplat\.gaussiansplatting'") {
        return "low_memory"
    }

    # Fall back to the most recent Android process-exit record.
    $FirstExit = ""

    if (
        $ExitText -match
        "(?s)ApplicationExitInfo #0:(.*?)(?=ApplicationExitInfo #1:|$)"
    ) {
        $FirstExit = $Matches[1]
    }

    if ($FirstExit -match "reason=3 \(LOW_MEMORY\)") {
        return "low_memory"
    }

    if ($FirstExit -match "reason=5 \(APP CRASH\(NATIVE\)\)") {
        return "native_crash"
    }

    if ($FirstExit -match "reason=10 \(USER REQUESTED\)") {
        return "user_requested"
    }

    return "unknown_runtime_failure"
}

# ------------------------------------------------------------
# Load and validate offline quality metrics.
# ------------------------------------------------------------
$QualityFiles = @(
    Get-ChildItem $StageRoot -Recurse -Filter "quality_metrics.json"
)

if ($QualityFiles.Count -ne 144) {
    throw "Expected 144 quality_metrics.json files, found $($QualityFiles.Count)."
}

$QualityMap = @{}

foreach ($File in $QualityFiles) {
    $Q = Get-Content $File.FullName -Raw | ConvertFrom-Json

    $Scene = ([string]$Q.scene).ToLowerInvariant()
    $RG = [double]$Q.gaussian_ratio
    $RR = [double]$Q.resolution_ratio

    $Key = "{0}|{1:F2}|{2:F2}" -f $Scene, $RG, $RR

    if ($QualityMap.ContainsKey($Key)) {
        throw "Duplicate quality configuration: $Key"
    }

    $QualityMap[$Key] = $Q
}

if ($QualityMap.Count -ne 144) {
    throw "Expected 144 unique quality configurations, found $($QualityMap.Count)."
}

# ------------------------------------------------------------
# Load final mobile profiling summaries.
# ------------------------------------------------------------
$SummaryFiles = @(
    Get-ChildItem $FinalRoot -Recurse -Filter "summary.csv"
)

if ($SummaryFiles.Count -ne 432) {
    throw "Expected 432 final summary.csv files, found $($SummaryFiles.Count)."
}

$Rows = foreach ($File in $SummaryFiles) {
    $M = Import-Csv $File.FullName | Select-Object -First 1

    if ($M.collection -ne "final") {
        throw "Non-final row found: $($File.FullName)"
    }

    $Scene = ([string]$M.scene).ToLowerInvariant()
    $RG = [double]$M.r_G
    $RR = [double]$M.r_R

    $Key = "{0}|{1:F2}|{2:F2}" -f $Scene, $RG, $RR

    if (-not $QualityMap.ContainsKey($Key)) {
        throw "No quality match for: $Key"
    }

    $Q = $QualityMap[$Key]

    [pscustomobject]@{
        scene                   = $Scene
        run_id                  = $M.run_id
        r_G                     = $RG
        r_R                     = $RR

        camera_id               = $M.camera_id
        camera_image            = $M.camera_image
        camera_fov_y_deg        = $M.camera_fov_y_deg

        model_size_bytes        = $M.model_size_bytes
        model_size_mib          = $M.model_size_mib
        gaussian_count          = $M.gaussian_count

        render_width            = $M.render_width
        render_height           = $M.render_height
        display_width           = $M.display_width
        display_height          = $M.display_height

        warmup_s                = $M.warmup_s
        measurement_s           = $M.measurement_s
        measured_frames         = $M.measured_frames

        mean_latency_ms         = $M.mean_latency_ms
        median_latency_ms       = $M.median_latency_ms
        p95_latency_ms          = $M.p95_latency_ms
        fps_equivalent          = $M.fps_equivalent

        mem_available_start_mib = $M.mem_available_start_mib
        swap_free_start_mib     = $M.swap_free_start_mib

        mean_rss_mib            = $M.mean_rss_mib
        max_rss_mib             = $M.max_rss_mib
        mean_graphics_mib       = $M.mean_graphics_mib
        max_graphics_mib        = $M.max_graphics_mib

        thermal_status_start    = $M.thermal_status_start
        thermal_status_end      = $M.thermal_status_end
        skin_temp_start_c       = $M.skin_temp_start_c
        skin_temp_end_c         = $M.skin_temp_end_c

        quality_view_count      = $Q.view_count
        PSNR                    = $Q.PSNR
        SSIM                    = $Q.SSIM
        LPIPS                   = $Q.LPIPS

        status                  = $M.status
        run_success             = if ($M.status -eq "ok") { 1 } else { 0 }
        failure_class           = Get-FailureClass -RunDir $File.DirectoryName -Status $M.status
        failure_reason          = $M.failure_reason
        failure_message         = $M.failure_message
    }
}

# ------------------------------------------------------------
# Validation.
# ------------------------------------------------------------
if ($Rows.Count -ne 432) {
    throw "Expected 432 joined rows, found $($Rows.Count)."
}

$UniqueConfigs = @(
    $Rows |
        ForEach-Object {
            "{0}|{1:F2}|{2:F2}" -f $_.scene, $_.r_G, $_.r_R
        } |
        Sort-Object -Unique
)

if ($UniqueConfigs.Count -ne 144) {
    throw "Expected 144 unique configurations, found $($UniqueConfigs.Count)."
}

$Failures = @($Rows | Where-Object { $_.run_success -eq 0 })

if ($Failures.Count -ne 5) {
    throw "Expected 5 failed runtime observations, found $($Failures.Count)."
}

$SceneAudit = $Rows |
    Group-Object scene |
    ForEach-Object {
        [pscustomobject]@{
            scene = $_.Name
            rows = $_.Count
            ok = @($_.Group | Where-Object status -eq "ok").Count
            failed = @($_.Group | Where-Object status -ne "ok").Count
        }
    } |
    Sort-Object scene

# ------------------------------------------------------------
# Save.
# ------------------------------------------------------------
New-Item $OutputDir -ItemType Directory -Force | Out-Null

$Rows |
    Sort-Object scene, r_G, r_R, run_id |
    Export-Csv $OutputCsv -NoTypeInformation -Encoding UTF8

Write-Host ""
Write-Host "=== FINAL DATASET ==="
$SceneAudit | Format-Table -AutoSize

Write-Host "ROWS                | $($Rows.Count) / 432"
Write-Host "UNIQUE CONFIGS      | $($UniqueConfigs.Count) / 144"
Write-Host "QUALITY CONFIGS     | $($QualityMap.Count) / 144"
Write-Host "SUCCESSFUL RUNS     | $(@($Rows | Where-Object run_success -eq 1).Count)"
Write-Host "FAILED RUNS         | $($Failures.Count)"
Write-Host "OUTPUT              | $OutputCsv"

Write-Host ""
Write-Host "=== FAILURE CLASSIFICATION ==="

$Failures |
    Group-Object failure_class |
    Select-Object Name, Count |
    Format-Table -AutoSize