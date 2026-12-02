param(
    [Parameter(Mandatory = $true)]
    [ValidateSet(
        "bicycle", "flowers", "garden", "stump", "treehill",
        "bonsai", "counter", "kitchen", "room"
    )]
    [string]$Scene,

    [ValidateSet("smoke", "final")]
    [string]$Mode = "smoke",

    [double[]]$RG,

    [double[]]$RR,

    [ValidateRange(1, 3)]
    [int]$N,

    [string]$DeviceState = "baseline_low_thermal_start",

    [switch]$DryRun
)

$ErrorActionPreference = "Stop"

$Repo = Resolve-Path (Join-Path $PSScriptRoot "..\..")
$SingleRun = Join-Path $PSScriptRoot "run_single_profile.ps1"
$ADB = "$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe"

$Scene = $Scene.ToLowerInvariant()

$StageRoot = Join-Path $env:USERPROFILE "Downloads\thesis-3dgs-mobile-staging"
$CameraJson = Join-Path $StageRoot "$Scene\cameras.json"

if (-not $DryRun -and -not (Test-Path $CameraJson)) {
    throw "Camera JSON not found: $CameraJson"
}

$Results = @()

if (-not (Test-Path $SingleRun)) {
    throw "Single-run profiler not found: $SingleRun"
}

$AllRG = @(1.00, 0.75, 0.50, 0.25)
$AllRR = @(1.00, 0.75, 0.50, 0.25)

function Get-ValidatedSubset {
    param(
        [double[]]$Values,
        [double[]]$Allowed,
        [string]$Name
    )

    if ($null -eq $Values -or $Values.Count -eq 0) {
        return @($Allowed)
    }

    $Out = New-Object System.Collections.Generic.List[double]

    foreach ($Value in $Values) {
        $V = [double]$Value

        if (-not ($Allowed -contains $V)) {
            $AllowedText = ($Allowed | ForEach-Object { "{0:0.00}" -f $_ }) -join ", "
            throw "Unsupported $Name value: $V. Allowed values: $AllowedText"
        }

        if (-not $Out.Contains($V)) {
            $Out.Add($V)
        }
    }

    return @($Out.ToArray())
}

$SubsetRequested = (
    $PSBoundParameters.ContainsKey("RG") -or
    $PSBoundParameters.ContainsKey("RR") -or
    $PSBoundParameters.ContainsKey("N")
)

if ($Mode -eq "smoke") {
    if ($SubsetRequested) {
        throw "Parameters -RG, -RR, and -N are only supported with -Mode final."
    }

    $Collection = "pilot"
    $RunIds = @("smoke_001")
    $Configs = @(
        @{ RG = 1.00; RR = 1.00 },
        @{ RG = 0.25; RR = 0.25 }
    )
}
else {
    $Collection = "final"

    $SelectedRG = Get-ValidatedSubset -Values $RG -Allowed $AllRG -Name "RG"
    $SelectedRR = Get-ValidatedSubset -Values $RR -Allowed $AllRR -Name "RR"

    if ($PSBoundParameters.ContainsKey("N")) {
        $RepeatCount = $N
    }
    elseif ($SubsetRequested) {
        $RepeatCount = 1
    }
    else {
        # Preserve legacy behavior:
        # & $SceneCollection -Scene "bicycle" -Mode "final"
        # means full 48-run collection (16 configs x 3 reps)
        $RepeatCount = 3
    }

    $RunIds = 1..$RepeatCount | ForEach-Object {
        "run_{0:D3}" -f $_
    }

    $Configs = @()
    foreach ($RGValue in $SelectedRG) {
        foreach ($RRValue in $SelectedRR) {
            $Configs += @{
                RG = $RGValue
                RR = $RRValue
            }
        }
    }
}

$StayAwakeBefore = $null

try {
    if (-not $DryRun) {
        if (-not (Test-Path $ADB)) {
            throw "ADB not found: $ADB"
        }

        $StayAwakeBefore = (
            & $ADB shell settings get global stay_on_while_plugged_in
        ).Trim()

        & $ADB shell svc power stayon usb

        $StayAwakeNow = (
            & $ADB shell settings get global stay_on_while_plugged_in
        ).Trim()

        if ($StayAwakeNow -ne "2") {
            throw "Failed to enable USB stay-awake. Current value: $StayAwakeNow"
        }

        Write-Host "STAY_AWAKE | enabled=usb | previous=$StayAwakeBefore"
    }

    foreach ($RunId in $RunIds) {
        foreach ($Config in $Configs) {
            $RGValue = [double]$Config.RG
            $RRValue = [double]$Config.RR

            $RGTag = "rg_{0:D3}" -f [int]([math]::Round($RGValue * 100))
            $RRTag = "rr_{0:D3}" -f [int]([math]::Round($RRValue * 100))

            $SummaryPath = Join-Path $Repo `
                "mobile_profiling\$Collection\$Scene\$RGTag\$RRTag\$DeviceState\$RunId\summary.csv"

            if (Test-Path $SummaryPath) {
                $Existing = Import-Csv $SummaryPath | Select-Object -First 1
                $Status = if ($Existing.status) {
                    "existing:$($Existing.status)"
                }
                else {
                    "existing"
                }

                Write-Host "SKIP | $RunId | r_G=$RGValue | r_R=$RRValue | $Status"
            }
            elseif ($DryRun) {
                $Status = "planned"
                Write-Host "PLAN | $RunId | r_G=$RGValue | r_R=$RRValue"
            }
            else {
                Write-Host ""
                Write-Host "============================================================"
                Write-Host "RUN | scene=$Scene | $RunId | r_G=$RGValue | r_R=$RRValue"
                Write-Host "============================================================"

                try {
                    & $SingleRun `
                        -Scene $Scene `
                        -RG $RGValue `
                        -RR $RRValue `
                        -Collection $Collection `
                        -CameraJson $CameraJson `
                        -DeviceState $DeviceState `
                        -RunId $RunId

                    if (Test-Path $SummaryPath) {
                        $Summary = Import-Csv $SummaryPath | Select-Object -First 1
                        $Status = if ($Summary.status) {
                            $Summary.status
                        }
                        else {
                            "unknown"
                        }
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
                scene  = $Scene
                mode   = $Mode
                run_id = $RunId
                r_G    = $RGValue
                r_R    = $RRValue
                status = $Status
            }
        }
    }
}
finally {
    if (-not $DryRun -and $null -ne $StayAwakeBefore) {
        try {
            if ($StayAwakeBefore -match '^\d+$') {
                & $ADB shell settings put global stay_on_while_plugged_in $StayAwakeBefore
            }
            else {
                & $ADB shell settings delete global stay_on_while_plugged_in
            }

            $StayAwakeAfter = (
                & $ADB shell settings get global stay_on_while_plugged_in
            ).Trim()

            Write-Host ""
            Write-Host "STAY_AWAKE | restored=$StayAwakeAfter"
        }
        catch {
            Write-Warning "Could not restore stay-awake setting automatically."
        }
    }
}

Write-Host ""
Write-Host "=== SCENE COLLECTION STATUS ==="

$Results |
    Format-Table scene, mode, run_id, r_G, r_R, status -AutoSize
