param(
    [string]$RunId = "run_001",
    [string]$DeviceState = "baseline_low_thermal_start",
    [switch]$DryRun
)

$ErrorActionPreference = "Stop"

$Repo = Resolve-Path (Join-Path $PSScriptRoot "..\..")
$SingleRun = Join-Path $PSScriptRoot "run_single_profile.ps1"

$ADB = "$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe"

$Scene = "bicycle"
$RGValues = @(1.00, 0.75, 0.50, 0.25)
$RRValues = @(1.00, 0.75, 0.50, 0.25)

$Results = @()

if (-not (Test-Path $ADB)) {
    throw "ADB not found: $ADB"
}

$StayAwakeBefore = (& $ADB shell settings get global stay_on_while_plugged_in).Trim()

try {
    if (-not $DryRun) {
        & $ADB shell svc power stayon usb

        $StayAwakeNow = (& $ADB shell settings get global stay_on_while_plugged_in).Trim()

        if ($StayAwakeNow -ne "2") {
            throw "Failed to enable USB stay-awake. Current value: $StayAwakeNow"
        }

        Write-Host "STAY_AWAKE | enabled=usb | previous=$StayAwakeBefore"
    }

    foreach ($RG in $RGValues) {
        foreach ($RR in $RRValues) {
            $RGTag = "rg_{0:D3}" -f [int]([math]::Round($RG * 100))
            $RRTag = "rr_{0:D3}" -f [int]([math]::Round($RR * 100))

            $RunDir = Join-Path $Repo `
                "mobile_profiling\pilot\$Scene\$RGTag\$RRTag\$DeviceState\$RunId"

            $SummaryPath = Join-Path $RunDir "summary.csv"

            if (Test-Path $SummaryPath) {
                Write-Host "SKIP | r_G=$RG | r_R=$RR | existing summary"

                $Results += [pscustomobject]@{
                    r_G = $RG
                    r_R = $RR
                    sweep_status = "existing"
                    path = $SummaryPath
                }

                continue
            }

            if ($DryRun) {
                Write-Host "PLAN | r_G=$RG | r_R=$RR | run=$RunId"

                $Results += [pscustomobject]@{
                    r_G = $RG
                    r_R = $RR
                    sweep_status = "planned"
                    path = $SummaryPath
                }

                continue
            }

            Write-Host ""
            Write-Host "============================================================"
            Write-Host "RUN | scene=$Scene | r_G=$RG | r_R=$RR | run=$RunId"
            Write-Host "============================================================"

            try {
                & $SingleRun `
                    -Scene $Scene `
                    -RG $RG `
                    -RR $RR `
                    -DeviceState $DeviceState `
                    -RunId $RunId

                if (Test-Path $SummaryPath) {
                    $Summary = Import-Csv $SummaryPath | Select-Object -First 1
                    $Status = if ($Summary.status) { $Summary.status } else { "unknown" }
                }
                else {
                    $Status = "missing_summary"
                }
            }
            catch {
                $Status = "script_error"
                Write-Warning $_.Exception.Message
            }

            $Results += [pscustomobject]@{
                r_G = $RG
                r_R = $RR
                sweep_status = $Status
                path = $SummaryPath
            }
        }
    }
}
finally {
    if (-not $DryRun) {
        if ($StayAwakeBefore -match '^\d+$') {
            & $ADB shell settings put global stay_on_while_plugged_in $StayAwakeBefore
        }
        else {
            & $ADB shell settings delete global stay_on_while_plugged_in
        }

        $StayAwakeAfter = (& $ADB shell settings get global stay_on_while_plugged_in).Trim()

        Write-Host ""
        Write-Host "STAY_AWAKE | restored=$StayAwakeAfter"
    }
}

Write-Host ""
Write-Host "=== BICYCLE PILOT SWEEP STATUS ==="

$Results |
    Format-Table r_G, r_R, sweep_status -AutoSize
