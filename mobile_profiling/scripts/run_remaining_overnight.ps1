param(
    [switch]$DryRun
)

$ErrorActionPreference = "Stop"

$Scenes = @("room", "stump", "treehill")
$Tags = @("100", "075", "050", "025")

$Repo = Resolve-Path (Join-Path $PSScriptRoot "..\..")
$SceneCollection = Join-Path $PSScriptRoot "run_scene_collection.ps1"
$StageRoot = Join-Path $env:USERPROFILE "Downloads\thesis-3dgs-mobile-staging"

$ADB = "$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe"
$Package = "com.msplat.gaussiansplatting"

# ------------------------------------------------------------
# Local preflight
# ------------------------------------------------------------
foreach ($Scene in $Scenes) {
    $SceneStage = Join-Path $StageRoot $Scene

    $Required = @(
        (Join-Path $SceneStage "cameras.json")
        foreach ($Tag in $Tags) {
            Join-Path $SceneStage "rg_$Tag\point_cloud.ply"
        }
    )

    $Missing = @($Required | Where-Object { -not (Test-Path $_) })

    if ($Missing.Count -gt 0) {
        throw "Missing $Scene assets:`n$($Missing -join "`n")"
    }
}

if (-not (Test-Path $SceneCollection)) {
    throw "Scene collector not found: $SceneCollection"
}

function Get-SummaryCount {
    param([string]$Scene)

    $FinalDir = Join-Path $Repo "mobile_profiling\final\$Scene"

    if (-not (Test-Path $FinalDir)) {
        return 0
    }

    return @(
        Get-ChildItem $FinalDir -Recurse -Filter "summary.csv" `
            -ErrorAction SilentlyContinue
    ).Count
}

# ------------------------------------------------------------
# Dry run: no phone changes, no profiling.
# ------------------------------------------------------------
if ($DryRun) {
    Write-Host "=== OVERNIGHT DRY RUN ==="
    Write-Host "No phone files/settings will be changed."
    Write-Host ""

    foreach ($Scene in $Scenes) {
        $Count = Get-SummaryCount $Scene

        Write-Host "------------------------------------------------------------"
        Write-Host "SCENE | $Scene | existing=$Count/48"
        Write-Host "------------------------------------------------------------"

        foreach ($Tag in $Tags) {
            $Local = Join-Path $StageRoot "$Scene\rg_$Tag\point_cloud.ply"
            $Bytes = (Get-Item $Local).Length

            Write-Host "LOCAL | ${Scene}_rg${Tag}.ply | $Bytes bytes"
        }

        & $SceneCollection `
            -Scene $Scene `
            -Mode "final" `
            -DryRun
    }

    Write-Host ""
    Write-Host "=== DRY RUN COMPLETE ==="
    exit 0
}

# ------------------------------------------------------------
# Real overnight collection
# ------------------------------------------------------------
if (-not (Test-Path $ADB)) {
    throw "ADB not found: $ADB"
}

if ((& $ADB get-state).Trim() -ne "device") {
    throw "Android device is not connected."
}

# Prevent Windows system sleep while this PowerShell process runs.
Add-Type @"
using System;
using System.Runtime.InteropServices;

public static class ThesisSleepControl
{
    [DllImport("kernel32.dll")]
    public static extern uint SetThreadExecutionState(uint flags);

    public const uint ES_CONTINUOUS      = 0x80000000;
    public const uint ES_SYSTEM_REQUIRED = 0x00000001;
}
"@

[ThesisSleepControl]::SetThreadExecutionState(
    [ThesisSleepControl]::ES_CONTINUOUS -bor
    [ThesisSleepControl]::ES_SYSTEM_REQUIRED
) | Out-Null

$StayAwakeBefore = (
    & $ADB shell settings get global stay_on_while_plugged_in
).Trim()

function Stage-Scene {
    param([string]$Scene)

    $SceneStage = Join-Path $StageRoot $Scene

    foreach ($Tag in $Tags) {
        $Local = Join-Path $SceneStage "rg_$Tag\point_cloud.ply"
        $PhoneName = "${Scene}_rg${Tag}.ply"
        $PhonePath = "files/$PhoneName"
        $Temp = "/data/local/tmp/$PhoneName"

        $LocalBytes = (Get-Item $Local).Length

        # Reuse an already-staged model when its exact byte size matches.
        & $ADB shell run-as $Package test -f $PhonePath
        $PhoneExists = ($LASTEXITCODE -eq 0)

        $PhoneBytes = ""

        if ($PhoneExists) {
            $PhoneBytes = (
                & $ADB shell run-as $Package stat -c %s $PhonePath
            ).Trim()
        }

        if (
            $PhoneBytes -match '^\d+$' -and
            [int64]$PhoneBytes -eq $LocalBytes
        ) {
            Write-Host "REUSE | $PhoneName | $LocalBytes bytes"
            continue
        }

        Write-Host ""
        Write-Host "STAGE | $PhoneName | $LocalBytes bytes"

        & $ADB shell rm -f $Temp

        & $ADB push $Local $Temp
        if ($LASTEXITCODE -ne 0) {
            throw "ADB push failed: $PhoneName"
        }

        $TempBytes = (& $ADB shell stat -c %s $Temp).Trim()

        if ([int64]$TempBytes -ne $LocalBytes) {
            throw "Temporary size mismatch: $PhoneName"
        }

        & $ADB shell run-as $Package cp $Temp $PhonePath
        if ($LASTEXITCODE -ne 0) {
            throw "App-private copy failed: $PhoneName"
        }

        $PhoneBytes = (
            & $ADB shell run-as $Package stat -c %s $PhonePath
        ).Trim()

        if ([int64]$PhoneBytes -ne $LocalBytes) {
            throw "App-private size mismatch: $PhoneName"
        }

        & $ADB shell rm -f $Temp

        Write-Host "STAGED | $PhoneName"
    }
}

function Remove-Scene {
    param([string]$Scene)

    foreach ($Tag in $Tags) {
        & $ADB shell run-as $Package rm -f `
            "files/${Scene}_rg${Tag}.ply"
    }

    Write-Host "CLEANED | $Scene models removed from phone"
}

try {
    # Keep phone awake across scene transitions.
    & $ADB shell svc power stayon usb

    foreach ($Scene in $Scenes) {
        Write-Host ""
        Write-Host "############################################################"
        Write-Host "OVERNIGHT SCENE | $Scene"
        Write-Host "############################################################"

        $ExistingCount = Get-SummaryCount $Scene

        if ($ExistingCount -eq 48) {
            Write-Host "SKIP COMPLETE | $Scene | 48/48 summaries already recorded"
            continue
        }

        Write-Host "RESUME | $Scene | existing=$ExistingCount/48"

        Stage-Scene $Scene

        & $SceneCollection `
            -Scene $Scene `
            -Mode "final"

        $FinalDir = Join-Path $Repo "mobile_profiling\final\$Scene"

        $Summaries = @(
            Get-ChildItem $FinalDir -Recurse -Filter "summary.csv" `
                -ErrorAction SilentlyContinue
        )

        Write-Host ""
        Write-Host ("VERIFY | {0} | {1}/48 summaries" -f `
            $Scene.ToUpperInvariant(), $Summaries.Count)

        $Summaries |
            ForEach-Object { Import-Csv $_.FullName } |
            Group-Object status |
            Select-Object Name, Count |
            Format-Table -AutoSize

        if ($Summaries.Count -ne 48) {
            throw "$Scene incomplete ($($Summaries.Count)/48). Models retained; overnight sequence stopped."
        }

        Remove-Scene $Scene
    }

    Write-Host ""
    Write-Host "============================================================"
    Write-Host "OVERNIGHT COLLECTION COMPLETE"
    Write-Host "ROOM + STUMP + TREEHILL = 144/144 observations recorded"
    Write-Host "============================================================"
}
finally {
    if ($StayAwakeBefore -match '^\d+$') {
        & $ADB shell settings put global stay_on_while_plugged_in `
            $StayAwakeBefore
    }
    else {
        & $ADB shell settings delete global stay_on_while_plugged_in
    }

    [ThesisSleepControl]::SetThreadExecutionState(
        [ThesisSleepControl]::ES_CONTINUOUS
    ) | Out-Null

    Write-Host ""
    Write-Host "RESTORED | phone stay-awake=$StayAwakeBefore | Windows sleep policy unchanged"
}
