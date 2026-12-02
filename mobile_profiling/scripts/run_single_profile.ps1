param(
    [string]$Scene = "bicycle",
    [double]$RG = 1.00,
    [double]$RR = 0.25,
    [double]$TargetFPS = 0,
    [switch]$ShowHud,
    [string]$ModelFile = "",
    [ValidateSet("pilot","final")]
    [string]$Collection = "pilot",
    [string]$CameraJson = "",
    [string]$DeviceState = "baseline_low_thermal_start",
    [string]$RunId = "run_002",
    [int]$MaxStartThermalStatus = 1,
    [double]$MaxStartSkinC = 37.5,
    [int]$StableChecks = 3,
    [int]$ThermalCheckSeconds = 20
)

$ErrorActionPreference = "Stop"

$ADB = "$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe"
$Package = "com.msplat.gaussiansplatting"
$Activity = "$Package/android.app.NativeActivity"

if (-not (Test-Path $ADB)) {
    throw "ADB not found: $ADB"
}

$Repo = Resolve-Path (Join-Path $PSScriptRoot "..\..")
Set-Location $Repo

$RGTag = "rg_{0:D3}" -f [int]([math]::Round($RG * 100))
$RRTag = "rr_{0:D3}" -f [int]([math]::Round($RR * 100))

$RunDir = Join-Path $Repo `
    "mobile_profiling\$Collection\$Scene\$RGTag\$RRTag\$DeviceState\$RunId"

New-Item -ItemType Directory -Force $RunDir | Out-Null

function Get-MatchLine {
    param(
        [object[]]$Text,
        [string]$Pattern,
        [ValidateSet("First","Last")]
        [string]$Take = "First"
    )

    $found = @(
        $Text | Select-String $Pattern
    )

    if ($found.Count -eq 0) {
        return $null
    }

    if ($Take -eq "Last") {
        return $found[-1].Line
    }

    return $found[0].Line
}

function Get-ThermalState {
    $thermal = & $ADB shell dumpsys thermalservice

    $statusLine = Get-MatchLine -Text $thermal -Pattern "^Thermal Status:"
    $skinLine = Get-MatchLine -Text $thermal -Pattern "mName=SKIN"

    if ($statusLine -notmatch 'Thermal Status:\s*(\d+)') {
        throw "Could not parse thermal status."
    }
    $status = [int]$Matches[1]

    if ($skinLine -notmatch 'mValue=([\d.]+)') {
        throw "Could not parse SKIN temperature."
    }
    $skin = [double]$Matches[1]

    return [pscustomobject]@{
        status = $status
        skin_c = $skin
    }
}

Write-Host ""
function Save-RunFailure {
    param(
        [string]$FailureMessage,
        [string]$FallbackReason = "RUNTIME_FAILURE"
    )

    $exitInfoPath = Join-Path $RunDir "exit_info.txt"
    $logcatPath = Join-Path $RunDir "logcat_tail.txt"

    $exitInfo = & $ADB shell dumpsys activity exit-info $Package
    $exitInfo | Set-Content -Encoding utf8 $exitInfoPath

    $filteredLog = & $ADB logcat -d -v threadtime |
        Select-String "MSplat|com\.msplat\.gaussiansplatting|Fatal signal|FATAL|SIGSEGV|SIGABRT|OutOfMemory|lowmemory|lmkd|VK_ERROR|device lost|abort" |
        Select-Object -Last 300

    Set-Content -Encoding utf8 -Path $logcatPath -Value $filteredLog

    $status = "failed_runtime"
    $failureReason = $FallbackReason
    $exitCode = $null
    $exitName = $null
    $exitRss = $null
    $failureTimestamp = $null

    $pidPattern = 'pid=' + [regex]::Escape([string]$AppPid) + '\b'

    $pidExitLine = Get-MatchLine -Text $exitInfo -Pattern $pidPattern

    if ($pidExitLine) {
        if ($pidExitLine -match 'reason=(\d+)\s+\(([^)]+)\)') {
            $exitCode = [int]$Matches[1]
            $exitName = $Matches[2]
            $failureReason = $exitName

            if ($exitCode -eq 3 -and $exitName -eq "LOW_MEMORY") {
                $status = "failed_low_memory"
            }
        }

        if ($pidExitLine -match 'rss=([^\s]+)') {
            $exitRss = $Matches[1]
        }

        if ($pidExitLine -match 'timestamp=([0-9-]+\s+[0-9:.]+)') {
            $failureTimestamp = $Matches[1]
        }
    }

    $failThermal = Get-ThermalState

    $failureSummary = [pscustomobject]@{
        scene                 = $Scene
        collection            = $Collection
        camera_id              = $CameraId
        camera_image           = $CameraImage
        camera_fov_y_deg       = [math]::Round($CameraFovY, 6)
        r_G                   = $RG
        r_R                   = $RR
        device_state          = $DeviceState
        run_id                = $RunId

        model_size_bytes        = $ModelSizeBytes
        model_size_mib          = [math]::Round($ModelSizeMiB, 3)
        mem_available_start_mib = [math]::Round($MemAvailableStartMiB, 3)
        swap_free_start_mib     = [math]::Round($SwapFreeStartMiB, 3)

        gaussian_count        = ""
        render_width          = ""
        render_height         = ""
        display_width         = ""
        display_height        = ""

        warmup_s              = 15
        measurement_s         = 30
        measured_frames       = 0

        mean_latency_ms       = ""
        median_latency_ms     = ""
        p95_latency_ms        = ""
        fps_equivalent        = ""

        mean_rss_mib           = ""
        max_rss_mib            = ""
        mean_graphics_mib      = ""
        max_graphics_mib       = ""

        thermal_status_start  = $pre.status
        thermal_status_end    = $failThermal.status
        skin_temp_start_c     = $pre.skin_c
        skin_temp_end_c       = $failThermal.skin_c

        status                = $status
        failure_reason        = $failureReason
        failure_message       = $FailureMessage
        failure_timestamp     = $failureTimestamp
        android_exit_reason   = $exitCode
        android_exit_name     = $exitName
        android_exit_rss      = $exitRss
    }

    $failureSummary |
        Export-Csv -NoTypeInformation -Encoding utf8 `
        (Join-Path $RunDir "summary.csv")

    & $ADB shell am force-stop --user 0 $Package

    Write-Host ""
    Write-Host "=== PROFILE FAILED ==="
    $failureSummary | Format-List

    Write-Host "Saved diagnostics:"
    Write-Host "  $exitInfoPath"
    Write-Host "  $logcatPath"
    Write-Host "  $(Join-Path $RunDir 'summary.csv')"
}
Write-Host "=== Thesis Mobile Profiling ==="
Write-Host "scene=$Scene | r_G=$RG | r_R=$RR | run=$RunId"
Write-Host "output=$RunDir"
Write-Host ""

# -------------------------------------------------------------------------
# -------------------------------------------------------------------------
# 0. Stage runtime profiling configuration.
# -------------------------------------------------------------------------
$SupportedRR = @(1.00, 0.75, 0.50, 0.25)

$RRSupported = $false
foreach ($Candidate in $SupportedRR) {
    if ([math]::Abs($Candidate - $RR) -lt 0.0001) {
        $RRSupported = $true
        break
    }
}

if (-not $RRSupported) {
    throw "Unsupported r_R=$RR. Expected one of: 1.00, 0.75, 0.50, 0.25."
}

$SupportedRG = @(1.00, 0.75, 0.50, 0.25)

$RGSupported = $false
foreach ($Candidate in $SupportedRG) {
    if ([math]::Abs($Candidate - $RG) -lt 0.0001) {
        $RGSupported = $true
        break
    }
}

if (-not $RGSupported) {
    throw "Unsupported r_G=$RG. Expected one of: 1.00, 0.75, 0.50, 0.25."
}

if ([string]::IsNullOrWhiteSpace($ModelFile)) {
    $SceneKey = $Scene.Trim().ToLowerInvariant()

    if ($SceneKey -notmatch '^[a-z0-9_-]+$') {
        throw "Cannot infer model filename from scene: $Scene"
    }

    $RGCode = "{0:D3}" -f [int]([math]::Round($RG * 100))
    $ModelFile = "{0}_rg{1}.ply" -f $SceneKey, $RGCode
}

if ([string]::IsNullOrWhiteSpace($ModelFile) -or $ModelFile -match '[\\/]') {
    throw "ModelFile must be a basename such as bicycle_rg100.ply."
}

$PhoneModelPath = "/data/user/0/$Package/files/$ModelFile"

& $ADB shell run-as $Package `
    ls $PhoneModelPath *> $null

if ($LASTEXITCODE -ne 0) {
    throw "Model is not staged on phone: $PhoneModelPath"
}

$ModelSizeBytesText = ((& $ADB shell run-as $Package stat -c %s $PhoneModelPath) | Select-Object -First 1).Trim()

if ($ModelSizeBytesText -notmatch '^\d+$') {
    throw "Could not read model size: $PhoneModelPath"
}

$ModelSizeBytes = [int64]$ModelSizeBytesText
$ModelSizeMiB = $ModelSizeBytes / 1MB

Write-Host ("MODEL | size_bytes={0} | size_mib={1:F3}" -f `
    $ModelSizeBytes, $ModelSizeMiB)

$CameraId = -1
$CameraImage = "legacy_default"

$CameraPX = 0.0
$CameraPY = 0.0
$CameraPZ = 3.0

$CameraFrontX = 0.0
$CameraFrontY = 0.0
$CameraFrontZ = -1.0

$CameraUpX = 0.0
$CameraUpY = 1.0
$CameraUpZ = 0.0

$CameraFovY = 45.0

if ([string]::IsNullOrWhiteSpace($CameraJson)) {
    if ($Collection -eq "final") {
        throw "Final collection requires -CameraJson."
    }
}
else {
    if (-not (Test-Path $CameraJson)) {
        throw "Camera JSON not found: $CameraJson"
    }

    $Cameras = Get-Content $CameraJson -Raw | ConvertFrom-Json
    $Camera = $Cameras |
        Where-Object { [int]$_.id -eq 0 } |
        Select-Object -First 1

    if ($null -eq $Camera) {
        throw "Camera id=0 not found: $CameraJson"
    }

    if ($Camera.position.Count -ne 3 -or
        $Camera.rotation.Count -ne 3 -or
        [double]$Camera.height -le 0 -or
        [double]$Camera.fy -le 0) {
        throw "Invalid canonical camera data: $CameraJson"
    }

    $R = $Camera.rotation
    $P = $Camera.position

    # cameras.json: C2W axes are +X right, +Y down, +Z forward.
    # Mobile renderer flips scene Z, so apply the same world-space transform.
    $CameraPX = [double]$P[0]
    $CameraPY = [double]$P[1]
    $CameraPZ = -[double]$P[2]

    $CameraFrontX =  [double]$R[0][2]
    $CameraFrontY =  [double]$R[1][2]
    $CameraFrontZ = -[double]$R[2][2]

    $CameraUpX = -[double]$R[0][1]
    $CameraUpY = -[double]$R[1][1]
    $CameraUpZ =  [double]$R[2][1]

    $CameraFovY = 2.0 * [Math]::Atan(
        [double]$Camera.height / (2.0 * [double]$Camera.fy)
    ) * 180.0 / [Math]::PI

    $CameraId = [int]$Camera.id
    $CameraImage = [string]$Camera.img_name

    Write-Host ("CAMERA | id={0} | image={1} | fov_y={2:F4}" -f `
        $CameraId, $CameraImage, $CameraFovY)

    Write-Host ("CAMERA | pos=({0:F4},{1:F4},{2:F4}) | front=({3:F4},{4:F4},{5:F4}) | up=({6:F4},{7:F4},{8:F4})" -f `
        $CameraPX, $CameraPY, $CameraPZ, `
        $CameraFrontX, $CameraFrontY, $CameraFrontZ, `
        $CameraUpX, $CameraUpY, $CameraUpZ)
}

$Invariant = [Globalization.CultureInfo]::InvariantCulture

$CameraConfigLines = @(
    [string]::Format($Invariant, "camera_px={0:R}", $CameraPX)
    [string]::Format($Invariant, "camera_py={0:R}", $CameraPY)
    [string]::Format($Invariant, "camera_pz={0:R}", $CameraPZ)
    [string]::Format($Invariant, "camera_front_x={0:R}", $CameraFrontX)
    [string]::Format($Invariant, "camera_front_y={0:R}", $CameraFrontY)
    [string]::Format($Invariant, "camera_front_z={0:R}", $CameraFrontZ)
    [string]::Format($Invariant, "camera_up_x={0:R}", $CameraUpX)
    [string]::Format($Invariant, "camera_up_y={0:R}", $CameraUpY)
    [string]::Format($Invariant, "camera_up_z={0:R}", $CameraUpZ)
    [string]::Format($Invariant, "camera_fov_y={0:R}", $CameraFovY)
)

$ProfileConfigPath = Join-Path $RunDir "profile_config.cfg"
$ShowHudValue = if ($ShowHud) { 1 } else { 0 }

@(
    "model=$ModelFile"
    "scene=$Scene"
    [string]::Format($Invariant, "r_G={0:F2}", $RG)
    [string]::Format($Invariant, "r_R={0:F2}", $RR)
    [string]::Format($Invariant, "target_fps={0:R}", $TargetFPS)
    "show_hud=$ShowHudValue"
    $CameraConfigLines
) | Set-Content -Encoding ascii $ProfileConfigPath

$PhoneTempConfig = "/data/local/tmp/thesis_profile.cfg"
$PhoneAppConfig = "/data/user/0/$Package/files/thesis_profile.cfg"

& $ADB shell rm -f $PhoneTempConfig
& $ADB push $ProfileConfigPath $PhoneTempConfig | Out-Host

if ($LASTEXITCODE -ne 0) {
    throw "Failed to push thesis_profile.cfg to phone."
}

& $ADB shell chmod 644 $PhoneTempConfig

& $ADB shell run-as $Package `
    cp $PhoneTempConfig $PhoneAppConfig

if ($LASTEXITCODE -ne 0) {
    throw "Failed to copy thesis_profile.cfg into app-private storage."
}

& $ADB shell rm -f $PhoneTempConfig

$PhoneConfig = @(
    & $ADB shell run-as $Package `
        cat $PhoneAppConfig
)

$ExpectedModelLine = "model=$ModelFile"
$ExpectedSceneLine = "scene=$Scene"
$ExpectedRGLine = [string]::Format($Invariant, "r_G={0:F2}", $RG)
$ExpectedRRLine = [string]::Format($Invariant, "r_R={0:F2}", $RR)
$ExpectedTargetFPSLine = [string]::Format($Invariant, "target_fps={0:R}", $TargetFPS)
$ExpectedShowHudLine = "show_hud=$ShowHudValue"

if (($PhoneConfig -notcontains $ExpectedModelLine) -or
    ($PhoneConfig -notcontains $ExpectedSceneLine) -or
    ($PhoneConfig -notcontains $ExpectedRGLine) -or
    ($PhoneConfig -notcontains $ExpectedRRLine) -or
    ($PhoneConfig -notcontains $ExpectedTargetFPSLine) -or
    ($PhoneConfig -notcontains $ExpectedShowHudLine)) {
    throw "App-private thesis_profile.cfg verification failed."
}

Write-Host (
    "PROFILE_CONFIG | $ExpectedModelLine | $ExpectedSceneLine | $ExpectedRGLine | " +
    "$ExpectedRRLine | $ExpectedTargetFPSLine | $ExpectedShowHudLine"
)

# 1. Stop previous renderer and wait for controlled starting state.
# -------------------------------------------------------------------------
& $ADB shell am force-stop --user 0 $Package

$stable = 0

while ($stable -lt $StableChecks) {
    $state = Get-ThermalState

    if (($state.status -le $MaxStartThermalStatus) -and ($state.skin_c -le $MaxStartSkinC)) {
        $stable++
    } else {
        $stable = 0
    }

    Write-Host ("THERMAL_GATE | status={0} | skin_c={1:F1} | stable={2}/{3}" -f `
        $state.status, $state.skin_c, $stable, $StableChecks)

    if ($stable -lt $StableChecks) {
        Start-Sleep -Seconds $ThermalCheckSeconds
    }
}

    $pre = $state

    $MemInfo = & $ADB shell cat /proc/meminfo

    $MemAvailableLine = Get-MatchLine -Text $MemInfo -Pattern '^MemAvailable:\s+\d+\s+kB$'
    $SwapFreeLine = Get-MatchLine -Text $MemInfo -Pattern '^SwapFree:\s+\d+\s+kB$'

    if ($MemAvailableLine -notmatch '^MemAvailable:\s+(\d+)\s+kB$') {
        throw "Could not parse MemAvailable from /proc/meminfo."
    }

    $MemAvailableStartMiB = [double]$Matches[1] / 1024.0

    if ($SwapFreeLine -notmatch '^SwapFree:\s+(\d+)\s+kB$') {
        throw "Could not parse SwapFree from /proc/meminfo."
    }

    $SwapFreeStartMiB = [double]$Matches[1] / 1024.0

    Write-Host ("MEM_PRE | mem_available_mib={0:F3} | swap_free_mib={1:F3}" -f `
        $MemAvailableStartMiB, $SwapFreeStartMiB)
Write-Host ("PRE | thermal_status={0} | skin_c={1:F1}" -f `
    $pre.status, $pre.skin_c)

# -------------------------------------------------------------------------
# 2. Launch exactly once.
# -------------------------------------------------------------------------
& $ADB logcat -c
& $ADB shell am start --user 0 -n $Activity | Out-Host

$AppPid = ""

while (-not $AppPid) {
    $PidOutput = & $ADB shell pidof $Package
    if ($PidOutput) {
        $AppPid = ($PidOutput | Select-Object -First 1).Trim()
    } else {
        $AppPid = ""
    }

    if (-not $AppPid) {
        Start-Sleep -Milliseconds 500
    }
}

Write-Host "PID=$AppPid"

# -------------------------------------------------------------------------
# 3. Wait for renderer profiling to complete.
# -------------------------------------------------------------------------
$resultLine = $null
$deadline = (Get-Date).AddMinutes(4)

while (-not $resultLine) {
    if ((Get-Date) -gt $deadline) {
        Save-RunFailure -FailureMessage "Timed out waiting for THESIS_PROFILE_RESULT." -FallbackReason "TIMEOUT"
        return
    }

    if (-not (& $ADB shell pidof $Package)) {
        Save-RunFailure -FailureMessage "Renderer process exited before profiling completed." -FallbackReason "PROCESS_EXITED"
        return
    }

    $resultLine = Get-MatchLine `
        -Text (& $ADB logcat --pid=$AppPid -d) `
        -Pattern "THESIS_PROFILE_RESULT status=ok" `
        -Take Last

    if (-not $resultLine) {
        Write-Host "$(Get-Date -Format 'HH:mm:ss') | profiling..."
        Start-Sleep -Seconds 5
    }
}

Write-Host $resultLine

$traceFileLine = Get-MatchLine `
    -Text (& $ADB logcat --pid=$AppPid -d) `
    -Pattern "THESIS_TRACE_FILE status=ok" `
    -Take Last

if (-not $traceFileLine) {
    throw "Renderer completed but thesis trace file was not confirmed."
}

Write-Host $traceFileLine

# Validate renderer-reported configuration.
if ($resultLine -notmatch 'r_R=([\d.]+)\s+splats=(\d+)\s+frames=(\d+)') {
    throw "Could not parse THESIS_PROFILE_RESULT."
}

$ReportedRR = [double]$Matches[1]
$GaussianCount = [int64]$Matches[2]
$ReportedFrames = [int]$Matches[3]

if ([math]::Abs($ReportedRR - $RR) -gt 0.0001) {
    throw "Requested r_R=$RR but renderer reported r_R=$ReportedRR."
}

# Resolve actual internal render dimensions from renderer log.
$resolutionLine = Get-MatchLine `
    -Text (& $ADB logcat --pid=$AppPid -d) `
    -Pattern "Thesis r_R=" `
    -Take Last

if ($resolutionLine -notmatch 'internal\s+(\d+)x(\d+),\s+display\s+(\d+)x(\d+)') {
    throw "Could not parse profiling resolution."
}

$RenderWidth = [int]$Matches[1]
$RenderHeight = [int]$Matches[2]
$DisplayWidth = [int]$Matches[3]
$DisplayHeight = [int]$Matches[4]

# -------------------------------------------------------------------------
# 4. Capture post-profile thermal state.
# -------------------------------------------------------------------------
$post = Get-ThermalState

Write-Host ("POST | thermal_status={0} | skin_c={1:F1}" -f `
    $post.status, $post.skin_c)

# -------------------------------------------------------------------------
# 5. Five steady-state memory samples, after timing measurement.
# -------------------------------------------------------------------------
$memSamples = @()

1..5 | ForEach-Object {
    $mem = & $ADB shell dumpsys meminfo $AppPid

    $graphicsLine = Get-MatchLine -Text $mem -Pattern "^\s*Graphics:"
    $totalLine = Get-MatchLine -Text $mem -Pattern "TOTAL PSS:.*TOTAL RSS:"

    if ($graphicsLine -notmatch 'Graphics:\s+(\d+)') {
        throw "Could not parse Graphics memory."
    }
    $graphicsKB = [int64]$Matches[1]

    if ($totalLine -notmatch 'TOTAL RSS:\s+(\d+)') {
        throw "Could not parse TOTAL RSS."
    }
    $rssKB = [int64]$Matches[1]

    $sample = [pscustomobject]@{
        sample      = $_
        rss_kb      = $rssKB
        graphics_kb = $graphicsKB
        rss_mib      = [math]::Round($rssKB / 1024.0, 3)
        graphics_mib = [math]::Round($graphicsKB / 1024.0, 3)
    }

    $memSamples += $sample

    Write-Host ("MEM {0} | rss_mib={1:F3} | graphics_mib={2:F3}" -f `
        $_, $sample.rss_mib, $sample.graphics_mib)

    Start-Sleep -Seconds 2
}

# -------------------------------------------------------------------------
# 6. Copy authoritative raw frame trace from phone.
# -------------------------------------------------------------------------
$tracePath = Join-Path $RunDir "trace.csv"

& $ADB exec-out run-as $Package `
    cat files/thesis_trace.csv |
    Set-Content -Encoding utf8 $tracePath

$trace = Import-Csv $tracePath

if ($trace.Count -ne $ReportedFrames) {
    throw "Trace rows ($($trace.Count)) do not match renderer frames ($ReportedFrames)."
}

# -------------------------------------------------------------------------
# 7. Derive summary from raw trace.
# -------------------------------------------------------------------------
$latencies = @(
    $trace | ForEach-Object {
        [double]$_.frame_latency_ms
    }
)

$sorted = @($latencies | Sort-Object)
$count = $sorted.Count
$mean = ($latencies | Measure-Object -Average).Average

if ($count % 2 -eq 0) {
    $median = ($sorted[$count / 2 - 1] + $sorted[$count / 2]) / 2
} else {
    $median = $sorted[[math]::Floor($count / 2)]
}

$p95Index = [math]::Ceiling(0.95 * $count) - 1
$p95 = $sorted[$p95Index]
$fpsEquivalent = 1000.0 / $mean

$meanRssMiB = ($memSamples.rss_mib | Measure-Object -Average).Average
$maxRssMiB = ($memSamples.rss_mib | Measure-Object -Maximum).Maximum
$meanGraphicsMiB = ($memSamples.graphics_mib | Measure-Object -Average).Average
$maxGraphicsMiB = ($memSamples.graphics_mib | Measure-Object -Maximum).Maximum

$summary = [pscustomobject]@{
    scene                 = $Scene
    collection            = $Collection
    camera_id              = $CameraId
    camera_image           = $CameraImage
    camera_fov_y_deg       = [math]::Round($CameraFovY, 6)
    r_G                   = $RG
    r_R                   = $RR
    device_state          = $DeviceState
    run_id                = $RunId

    model_size_bytes        = $ModelSizeBytes
    model_size_mib          = [math]::Round($ModelSizeMiB, 3)
    mem_available_start_mib = [math]::Round($MemAvailableStartMiB, 3)
    swap_free_start_mib     = [math]::Round($SwapFreeStartMiB, 3)

    gaussian_count        = $GaussianCount

    render_width          = $RenderWidth
    render_height         = $RenderHeight
    display_width         = $DisplayWidth
    display_height        = $DisplayHeight

    warmup_s              = 15
    measurement_s         = 30
    measured_frames       = $count

    mean_latency_ms       = [math]::Round($mean, 3)
    median_latency_ms     = [math]::Round($median, 3)
    p95_latency_ms        = [math]::Round($p95, 3)
    fps_equivalent        = [math]::Round($fpsEquivalent, 3)

    mean_rss_mib           = [math]::Round($meanRssMiB, 3)
    max_rss_mib            = [math]::Round($maxRssMiB, 3)
    mean_graphics_mib      = [math]::Round($meanGraphicsMiB, 3)
    max_graphics_mib       = [math]::Round($maxGraphicsMiB, 3)

    thermal_status_start  = $pre.status
    thermal_status_end    = $post.status
    skin_temp_start_c     = $pre.skin_c
    skin_temp_end_c       = $post.skin_c

    status                = "ok"
}

$summary |
    Export-Csv -NoTypeInformation -Encoding utf8 `
    (Join-Path $RunDir "summary.csv")

$memSamples |
    Export-Csv -NoTypeInformation -Encoding utf8 `
    (Join-Path $RunDir "memory_samples.csv")

# -------------------------------------------------------------------------
# 8. Stop renderer.
# -------------------------------------------------------------------------
& $ADB shell am force-stop --user 0 $Package

Write-Host ""
Write-Host "=== PROFILE COMPLETE ==="
$summary | Format-List

Write-Host "Saved:"
Write-Host "  $RunDir\trace.csv"
Write-Host "  $RunDir\memory_samples.csv"
Write-Host "  $RunDir\summary.csv"
