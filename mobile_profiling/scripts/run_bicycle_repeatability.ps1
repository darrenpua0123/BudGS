param(
    [string]$DeviceState = "baseline_low_thermal_start",
    [switch]$DryRun
)

$ErrorActionPreference = "Stop"

$Repo = Resolve-Path (Join-Path $PSScriptRoot "..\..")
$SingleRun = Join-Path $PSScriptRoot "run_single_profile.ps1"
$ADB = "$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe"

$Scene = "bicycle"
$RunIds = @("run_006", "run_007")

$Configs = @(
    @{ RG = 1.00; RR = 1.00 },
    @{ RG = 1.00; RR = 0.25 },
    @{ RG = 0.50; RR = 0.50 },
    @{ RG = 0.25; RR = 1.00 },
    @{ RG = 0.25; RR = 0.25 }
)

$Results = @()

$StayAwakeBefore = (& $ADB shell settings get global stay_on_while_plugged_in).Trim()

try {
    if (-not $DryRun) {
        & $ADB shell svc power stayon usb

        $StayAwakeNow = (& $ADB shell settings get global stay_on_while_plugged_in).Trim()

        if ($StayAwakeNow -ne "2") {
            throw "Failed to enable USB stay-awake."
        }

        Write-Host "STAY_AWAKE | enabled=usb | previous=$StayAwakeBefore"
    }

    foreach ($RunId in $RunIds) {
        foreach ($Config in $Configs) {
            $RG = [double]$Config.RG
            $RR = [double]$Config.RR

            $RGTag = "rg_{0:D3}" -f [int]([math]::Round($RG * 100))
            $RRTag = "rr_{0:D3}" -f [int]([math]::Round($RR * 100))

            $SummaryPath = Join-Path $Repo `
                "mobile_profiling\pilot\$Scene\$RGTag\$RRTag\$DeviceState\$RunId\summary.csv"

            if (Test-Path $SummaryPath) {
                Write-Host "SKIP | $RunId | r_G=$RG | r_R=$RR"

                $Status = "existing"
            }
            elseif ($DryRun) {
                Write-Host "PLAN | $RunId | r_G=$RG | r_R=$RR"

                $Status = "planned"
            }
            else {
                Write-Host ""
                Write-Host "============================================================"
                Write-Host "RUN | $RunId | r_G=$RG | r_R=$RR"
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
            }

            $Results += [pscustomobject]@{
                run_id = $RunId
                r_G = $RG
                r_R = $RR
                status = $Status
            }
        }
    }
}
finally {
    if (-not $DryRun) {
        & $ADB shell settings put global stay_on_while_plugged_in $StayAwakeBefore

        $StayAwakeAfter = (& $ADB shell settings get global stay_on_while_plugged_in).Trim()
        Write-Host ""
        Write-Host "STAY_AWAKE | restored=$StayAwakeAfter"
    }
}

Write-Host ""
Write-Host "=== BICYCLE REPEATABILITY STATUS ==="

$Results |
    Format-Table run_id, r_G, r_R, status -AutoSize
