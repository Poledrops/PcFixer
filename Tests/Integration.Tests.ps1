#requires -Version 5.1
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

$project = Split-Path -Parent $PSScriptRoot
$launcher = Join-Path $project 'pcfixer.cmd'
$env:PCFIXER_NO_ELEVATE = '1'
. (Join-Path $project 'Modules\Maintenance.ps1')
. (Join-Path $project 'Modules\Performance.ps1')
. (Join-Path $project 'Modules\Menu.ps1')
. (Join-Path $project 'Modules\Interface.ps1')
. (Join-Path $project 'Modules\PdfReport.ps1')

function Assert-PCFixerIntegration {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

function Invoke-PCFixerTestJson {
    param([string[]]$Arguments)
    $output = @(& $launcher @Arguments -Json)
    if ($LASTEXITCODE -ne 0) { throw ('Launcher failed with exit code {0}.' -f $LASTEXITCODE) }
    ($output -join [Environment]::NewLine) | ConvertFrom-Json -ErrorAction Stop
}

$directory = Join-Path $PSScriptRoot ('integration-fixture-' + [guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($directory)
$beforePath = Join-Path $directory 'before.csv'
$afterPath = Join-Path $directory 'after.csv'
$manifestPath = Join-Path $directory 'comparison.json'
$binaryPath = Join-Path $directory 'compression.log'
$ledgerPrefix = Join-Path $directory ('txn-' + [guid]::NewGuid().ToString('D'))
$historyHtml = Join-Path $directory 'history.html'
$artifacts = @($beforePath, $afterPath, $manifestPath, $binaryPath, $historyHtml, "$ledgerPrefix.staging", "$ledgerPrefix.intent.json")

try {
    $missing = Resolve-PCFixerLocalDataFile -Path $beforePath -Extension '.csv' -AllowMissingLeaf
    Assert-PCFixerIntegration ($missing -eq $beforePath) 'A validated future capture path should be permitted before creation.'
    $help = & $launcher -Action Help
    Assert-PCFixerIntegration ($LASTEXITCODE -eq 0 -and ($help -join ' ') -match 'PCFixer') 'CMD launcher Help failed.'
    $actions = @((Get-Command (Join-Path $project 'PCFixer.ps1')).Parameters['Action'].Attributes |
        Where-Object { $_ -is [Management.Automation.ValidateSetAttribute] } | ForEach-Object { $_.ValidValues })
    $undocumented = @($actions | Where-Object { $_ -notin @('Menu','Help') -and ($help -join "`n") -notmatch "-Action $_\b" })
    Assert-PCFixerIntegration ($actions.Count -gt 2 -and $undocumented.Count -eq 0) ('Help must list every action. Missing: ' + ($undocumented -join ', '))
    $unknownActions = @(Get-PCFixerMenuGroups | ForEach-Object { $_.Items.Values } | ForEach-Object { $_[1] } | Where-Object { $_ -notin $actions })
    Assert-PCFixerIntegration ($unknownActions.Count -eq 0) 'Every dashboard entry must name a supported action.'

    function Read-Host { param($Prompt) '  "C:\Kare kayitlari\oyun.csv"  ' }
    try { Assert-PCFixerIntegration ((Read-PCFixerPathInput 'CSV') -ceq 'C:\Kare kayitlari\oyun.csv') 'A dragged-in quoted path must be accepted.' }
    finally { Remove-Item -LiteralPath Function:\Read-Host }

    $quickFixture = [pscustomobject]@{
        Disk = [pscustomobject]@{ Availability = 'Available'; Volumes = @([pscustomobject]@{ DriveLetter = 'C'; SizeBytes = 100GB; FreeBytes = 5GB; FreePercent = 5 }) }
        Defender = [pscustomobject]@{ RunningMode = 'Normal'; AntivirusEnabled = $true; RealTimeProtectionEnabled = $true; SignaturesOutOfDate = $false }
        Firewall = [pscustomobject]@{ Availability = 'Available'; Profiles = @([pscustomobject]@{ Name = 'Public'; Enabled = $true }) }
        WindowsUpdate = [pscustomobject]@{ State = 'Required' }
        Timeline = [pscustomobject]@{ StartUtc = '2026-12-01T00:00:00Z'; EndUtc = '2026-12-02T00:00:00Z'; Availability = 'Available'; Truncated = $false; Events = @() }
    }
    $quickText = @(Write-PCFixerQuickCheck $quickFixture 6>&1 | ForEach-Object { $_.MessageData.Message }) -join "`n"
    Assert-PCFixerIntegration ($quickText -match '(?s)\[Kritik\] C:.*\[Uyarı\] Windows Update') 'Quick check must rank low disk space before a pending restart and show next steps.'
    $quickFixture.Disk.Volumes[0].FreeBytes = 60GB
    $quickFixture.WindowsUpdate.State = 'NotReported'
    $quickText = @(Write-PCFixerQuickCheck $quickFixture 6>&1 | ForEach-Object { $_.MessageData.Message }) -join "`n"
    Assert-PCFixerIntegration ($quickText -match 'öncelikli bulgu yok' -and $quickText -notmatch '\[(Kritik|Uyarı)\]') 'A healthy quick check must not invent findings.'
    $routingLauncher = Join-Path $directory 'routing.cmd'
    $routingScript = Join-Path $directory 'PCFixer.ps1'
    $artifacts += @($routingLauncher, $routingScript)
    $launcherBody = [IO.File]::ReadAllText($launcher).Replace('"%SystemRoot%\System32\fltmc.exe" >nul 2>&1 && goto run', 'rem Test a standard session.')
    $elevationStart = $launcherBody.IndexOf(':elevate' + [Environment]::NewLine, [StringComparison]::Ordinal)
    if ($elevationStart -lt 0) { $elevationStart = $launcherBody.IndexOf(":elevate`n", [StringComparison]::Ordinal) }
    $runStart = $launcherBody.IndexOf(':run' + [Environment]::NewLine, [StringComparison]::Ordinal)
    if ($runStart -lt 0) { $runStart = $launcherBody.IndexOf(":run`n", [StringComparison]::Ordinal) }
    Assert-PCFixerIntegration ($elevationStart -ge 0 -and $runStart -gt $elevationStart) 'Launcher fixture must replace the elevation branch.'
    $launcherBody = $launcherBody.Substring(0, $elevationStart) + ":elevate`r`nexit /b 42`r`n`r`n" + $launcherBody.Substring($runStart)
    Assert-PCFixerIntegration (-not $launcherBody.Contains('-Verb RunAs')) 'Launcher fixture must never request elevation.'
    [IO.File]::WriteAllText($routingLauncher, $launcherBody)
    [IO.File]::WriteAllText($routingScript, @'
param([string]$Action, [switch]$Json, [string]$Path)
[pscustomobject]@{ Action = $Action; Json = [bool]$Json; Path = $Path } | ConvertTo-Json -Compress
'@)
    $noElevationBefore = $env:PCFIXER_NO_ELEVATE
    try {
        $env:PCFIXER_NO_ELEVATE = $null
        foreach ($action in @('GameBenchmark','Troubleshoot','Verify','AutoMaintenance')) {
            $forwarded = & $routingLauncher -Json -Path 'capture with spaces.csv' -Action $action
            Assert-PCFixerIntegration ($LASTEXITCODE -eq 0) "Launcher routed reordered $action arguments to elevation."
            $forwarded = $forwarded | ConvertFrom-Json
            Assert-PCFixerIntegration ($forwarded.Action -eq $action -and $forwarded.Json -and $forwarded.Path -eq 'capture with spaces.csv') 'Launcher must forward the original arguments.'
        }
        $forwarded = & $routingLauncher -Json '-Action:GameBenchmark'
        Assert-PCFixerIntegration ($LASTEXITCODE -eq 0 -and ($forwarded | ConvertFrom-Json).Action -eq 'GameBenchmark') 'Colon syntax must take the same direct route.'
        & $routingLauncher -Action Integrity
        Assert-PCFixerIntegration ($LASTEXITCODE -eq 42) 'Integrity must still require administrator privileges.'
    }
    finally { $env:PCFIXER_NO_ELEVATE = $noElevationBefore }

    $rejectedPdf = & $launcher -Action AutoMaintenance -ReportPath (Join-Path $directory 'missing\report.pdf') -Json
    $reportExit = $LASTEXITCODE
    $rejectedReport = ($rejectedPdf -join [Environment]::NewLine) | ConvertFrom-Json
    Assert-PCFixerIntegration ($reportExit -eq 1 -and $rejectedReport.Failed -and -not $rejectedReport.MaintenanceFailed -and $rejectedReport.Results.Count -eq 0 -and
        $rejectedReport.ReportOutputs[0].State -eq 'Failed') 'The CMD entry point must refuse an invalid explicit PDF destination before doing maintenance.'
    $groups = @(Get-PCFixerMenuGroups)
    $keys = @(foreach ($group in $groups) { $group.Items.Keys })
    $expectedKeys = @(1..29 | ForEach-Object { [string]$_ })
    Assert-PCFixerIntegration (@($keys | Sort-Object -Unique).Count -eq 29 -and @(Compare-Object $expectedKeys $keys).Count -eq 0) 'The dashboard must offer every numeric action exactly once.'
    $fixtureWindows = [pscustomobject]@{ WindowsFamily = 'Windows 11'; BuildNumber = 26300; IsAdministrator = $false }
    foreach ($width in @(32, 60, 79, 110)) {
        $line = [Text.StringBuilder]::new()
        $screen = @(foreach ($chunk in (Write-PCFixerDashboard -Compatibility $fixtureWindows -Groups $groups -Width $width 6>&1)) {
            [void]$line.Append($chunk.MessageData.Message)
            if (-not $chunk.MessageData.NoNewLine) {
                $line.ToString()
                [void]$line.Clear()
            }
        })
        $overflow = @($screen | Where-Object { $_.Length -gt $width })
        Assert-PCFixerIntegration ($overflow.Count -eq 0) ("The {0}-column dashboard wraps some content." -f $width)
        $header = ($screen -join ' ')
        $hasContent = $header -match 'PCFixer' -and $header -match '[▀▄█]' -and $header -match '01\s+Sistem profili' -and $header -match '24\s+Uygulama testi'
        Assert-PCFixerIntegration $hasContent ("The {0}-column dashboard is missing branding or navigation." -f $width)
    }
    $profile = Invoke-PCFixerTestJson -Arguments @('-Action','Profile')
    $validRuntime = $profile.Compatibility.IsSupported -and $profile.Compatibility.PowerShellVersion -match '^5\.1\.'
    Assert-PCFixerIntegration $validRuntime 'Profile failed to report a supported Windows PowerShell 5.1 runtime.'
    $preview = Invoke-PCFixerTestJson -Arguments @('-Action','CleanupPreview')
    Assert-PCFixerIntegration ($preview.PSObject.Properties.Name -contains 'Count') 'Cleanup preview returned an invalid JSON document.'
    $display = Invoke-PCFixerTestJson -Arguments @('-Action','DisplayRefresh')
    Assert-PCFixerIntegration ($display.PSObject.Properties.Name -contains 'Screens') 'Display refresh must be available through the CMD launcher.'
    $quick = Invoke-PCFixerTestJson -Arguments @('-Action','QuickCheck','-EventDays','1')
    Assert-PCFixerIntegration ($quick.Disk.Availability -in @('Available','Partial','Unavailable') -and $quick.Firewall.Profiles.Count -eq 3 -and $quick.Timeline.Events.Count -le 5) 'Quick check must return bounded diagnostics through the CMD launcher.'
    $localIncidentTime = (Get-Date).AddHours(-1).ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture)
    $timeline = Invoke-PCFixerTestJson -Arguments @('-Action','IncidentTimeline','-IncidentTime',$localIncidentTime)
    Assert-PCFixerIntegration ($timeline.Availability -in @('Available','Partial','Unavailable') -and $timeline.Events.Count -le 100 -and $timeline.IncidentUtc) 'Timeline must accept a local incident date containing a space through the CMD launcher.'
    $troubleshoot = Invoke-PCFixerTestJson -Arguments @('-Action','Troubleshoot','-Symptom','UnexpectedShutdown','-IncidentTime',$localIncidentTime)
    Assert-PCFixerIntegration ($troubleshoot.Symptom -eq 'UnexpectedShutdown' -and $troubleshoot.Timeline.IncidentUtc -eq $timeline.IncidentUtc -and $troubleshoot.NextStep) 'Troubleshoot must report a next step for the requested incident window through the CMD launcher.'
    $mainMenu = @(Write-PCFixerDashboard -Compatibility $fixtureWindows -MainMenu -Width 79 6>&1)
    Assert-PCFixerIntegration (($mainMenu.MessageData.Message -join ' ') -match '4\s+Sorunumu bul') 'The main dashboard must expose guided troubleshooting on key 4.'
    $null = & $launcher -Action History -ReportPath $historyHtml
    Assert-PCFixerIntegration ($LASTEXITCODE -eq 0 -and ([IO.File]::ReadAllText($historyHtml)).Contains('Son 30 günün bakım trendi')) 'Maintenance history chart must export through the CMD launcher.'

    $header = 'Application,ProcessID,SwapChainAddress,PresentedFrameTimeMs'
    [IO.File]::WriteAllLines($beforePath, [string[]]@($header, 'test.exe,20,0xb,10', 'test.exe,20,0xb,10', 'test.exe,20,0xb,10'))
    [IO.File]::WriteAllLines($afterPath, [string[]]@($header, 'test.exe,21,0xc,8', 'test.exe,21,0xc,8', 'test.exe,21,0xc,8'))
    $frame = Invoke-PCFixerTestJson -Arguments @('-Action','Frames','-Path',$beforePath)
    Assert-PCFixerIntegration ($frame.AverageFps -eq 100 -and $frame.FrameIntervals -ge 2) 'CLI frame measurements differ from the fixture.'
    $targets = @(Invoke-PCFixerTestJson -Arguments @('-Action','Targets','-Path',$beforePath))
    Assert-PCFixerIntegration ($targets.Count -eq 1 -and $targets[0].Application -eq 'test.exe') 'CLI CSV target selection failed.'

    $context = @{
        Scenario = 'Fixture'; GraphicsSettings = 'Test'; Hardware = 'Test'; Driver = 'Test'
        WindowsBuild = [string]$profile.Compatibility.BuildNumber; GameVersion = 'Test'; CaptureTool = 'Test'
        BenchmarkDurationSeconds = 30
    }
    $manifest = @{ BeforePath = @($beforePath); AfterPath = @($afterPath); BeforeContext = $context; AfterContext = $context }
    [IO.File]::WriteAllText($manifestPath, (ConvertTo-Json -InputObject $manifest -Depth 4), [Text.Encoding]::UTF8)
    $ab = Invoke-PCFixerTestJson -Arguments @('-Action','Compare','-Manifest',$manifestPath)
    $validComparison = $ab.Before.AverageFps -eq 100 -and $ab.After.AverageFps -eq 125 -and -not $ab.EvidencePassed
    Assert-PCFixerIntegration $validComparison 'CLI comparison failed to distinguish measured fixture rates from evidence eligibility.'

    Initialize-PCFixerLogCompression -PrivateDirectory $directory
    [IO.File]::WriteAllText("$ledgerPrefix.staging", 'intent')
    [PCFixer.JournalFiles]::PublishIntent($ledgerPrefix)
    Assert-PCFixerIntegration (-not [IO.File]::Exists("$ledgerPrefix.staging") -and [IO.File]::ReadAllText("$ledgerPrefix.intent.json") -eq 'intent') 'Native journal publication was not atomic.'
    [IO.File]::WriteAllText("$ledgerPrefix.staging", 'second intent')
    $noOverwrite = $false
    try { [PCFixer.JournalFiles]::PublishIntent($ledgerPrefix) } catch { $noOverwrite = $true }
    Assert-PCFixerIntegration ($noOverwrite -and [IO.File]::ReadAllText("$ledgerPrefix.intent.json") -eq 'intent') 'Journal publication overwrote an existing intent.'
    $data = New-Object byte[] (2MB)
    for ($index = 0; $index -lt $data.Length; $index += 1024) { $data[$index] = 42 }
    [IO.File]::WriteAllBytes($binaryPath, $data)
    [IO.File]::SetLastWriteTimeUtc($binaryPath, [DateTime]::UtcNow.AddDays(-60))
    $hash = (Get-FileHash -LiteralPath $binaryPath -Algorithm SHA256).Hash
    $lastWrite = [IO.File]::GetLastWriteTimeUtc($binaryPath).Ticks
    $type = [PCFixer.CbsLogCompression]
    $refused = $false
    try { $null = $type::Inspect($binaryPath) }
    catch { $refused = $_.Exception.Message -match 'canonical rotated Windows CBS logs' }
    Assert-PCFixerIntegration $refused 'The native cleanup scope accepted an application-owned path.'

    $drive = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($binaryPath))
    if ($drive.DriveType -eq 'Fixed' -and $drive.DriveFormat -eq 'NTFS') {
        Add-Type -Path (Join-Path $project 'Native\DiskUsage.cs') -ErrorAction Stop
        $beforeCompression = [PCFixer.DiskUsageScan]::Measure($directory,100,5000)
        $open = $type.GetMethod('Open', [Reflection.BindingFlags]'NonPublic,Static')
        $writeCompression = $type.GetMethod('WriteCompression', [Reflection.BindingFlags]'NonPublic,Static')
        $defaultStream = $type.GetMethod('AssertOnlyDefaultStream', [Reflection.BindingFlags]'NonPublic,Static')
        $readSnapshot = $type.GetMethod('ReadSnapshot', [Reflection.BindingFlags]'NonPublic,Static')
        $handle = $open.Invoke($null, [object[]]@([string]$binaryPath, [uint32]3221225472, [uint32]0, [uint32]2097152))
        try {
            $null = $defaultStream.Invoke($null, [object[]]@($handle.PSObject.BaseObject))
            $original = $readSnapshot.Invoke($null, [object[]]@($handle.PSObject.BaseObject))
            $null = $writeCompression.Invoke($null, [object[]]@($handle.PSObject.BaseObject, [uint16]1))
            $compressed = $readSnapshot.Invoke($null, [object[]]@($handle.PSObject.BaseObject))
            Assert-PCFixerIntegration ($original.Identity -eq $compressed.Identity -and $original.Length -eq $compressed.Length -and
                $compressed.Allocation -lt $original.Allocation) 'NTFS did not report valid identity and allocation after compression.'
        }
        finally { $handle.Dispose() }
        Assert-PCFixerIntegration ([bool]([IO.File]::GetAttributes($binaryPath) -band [IO.FileAttributes]::Compressed)) 'NTFS did not report compression.'
        $afterCompression = [PCFixer.DiskUsageScan]::Measure($directory,100,5000)
        Assert-PCFixerIntegration ($beforeCompression.Folders[0].Complete -and $afterCompression.Folders[0].Complete -and
            $beforeCompression.RootFilesBytes - $afterCompression.RootFilesBytes -eq $original.Allocation - $compressed.Allocation) 'Disk-space diagnosis must observe actual NTFS allocation saved by compression.'
        $handle = $open.Invoke($null, [object[]]@([string]$binaryPath, [uint32]3221225472, [uint32]0, [uint32]2097152))
        try { $null = $writeCompression.Invoke($null, [object[]]@($handle.PSObject.BaseObject, [uint16]0)) }
        finally { $handle.Dispose() }
        Assert-PCFixerIntegration (-not ([IO.File]::GetAttributes($binaryPath) -band [IO.FileAttributes]::Compressed)) 'NTFS did not restore compression state.'
        Assert-PCFixerIntegration ((Get-FileHash -LiteralPath $binaryPath -Algorithm SHA256).Hash -eq $hash -and
            [IO.File]::GetLastWriteTimeUtc($binaryPath).Ticks -eq $lastWrite) 'NTFS round-trip did not preserve bytes and last-write time.'
    }
    else { Write-Host 'Native compression round-trip skipped because the fixture volume is not local fixed NTFS.' }

    $scanTimer = [Diagnostics.Stopwatch]::StartNew()
    $pollTimes = [Collections.Generic.List[long]]::new()
    $scan = Invoke-PCFixerNative -Tool 'WindowsPowerShell\v1.0\powershell.exe' `
        -Arguments '-NoProfile -NonInteractive -Command "Start-Sleep -Milliseconds 900; exit 0"' -Stage 'Silent fixture' -OnPoll {
            $pollTimes.Add($scanTimer.ElapsedMilliseconds)
            $pollTimes.Count -eq 2
        }
    Assert-PCFixerIntegration ($scan.ExitCode -eq 0 -and $pollTimes.Count -eq 2 -and
        ($scanTimer.ElapsedMilliseconds - $pollTimes[1]) -ge 500) 'A silent scan must acknowledge a stop request while the child continues to its normal exit.'
    $expired = Invoke-PCFixerNative -Tool 'WindowsPowerShell\v1.0\powershell.exe' `
        -Arguments '-NoProfile -NonInteractive -Command "Start-Sleep -Seconds 20"' -Stage 'Timeout fixture' -TimeoutMilliseconds 600
    Assert-PCFixerIntegration ($expired.State -eq 'TimedOut' -and $null -eq $expired.ExitCode -and $expired.ElapsedSeconds -lt 8) 'A silent hung child must report a bounded timeout rather than a clean check.'

    function Get-PCFixerCompatibility { [pscustomobject]@{ IsSupported = $true; IsAdministrator = $true } }
    function Write-PCFixerProgress { param($Percent, $Stage) }
    function Invoke-PCFixerNative {
        param($Tool, $Arguments, $Stage)
        if ($Tool -eq 'sfc.exe' -and $script:fixtureSfcFinding) {
            Get-PCFixerNativeCheckResult -Tool $Tool -Arguments $Arguments -Stage $Stage -ExitCode 0 -Output 'Windows Resource Protection found integrity violations.'
        }
        else { [pscustomobject]@{ Tool = $Tool; Arguments = $Arguments; State = 'Clear'; ExitCode = 0; Volume = $null; Status = 'Clear'; Detail = ''; NextStep = '' } }
    }
    $script:fixtureSfcFinding = $false
    $integrity = @(Invoke-PCFixerSystemCheck -Check Integrity)
    $toolsAndFlags = ($integrity | ForEach-Object { '{0} {1}' -f $_.Tool, $_.Arguments }) -join '|'
    Assert-PCFixerIntegration ($toolsAndFlags -ceq 'dism.exe /English /Online /Cleanup-Image /ScanHealth|dism.exe /English /Online /Cleanup-Image /CheckHealth|sfc.exe /verifyonly') 'Unexpected Windows integrity dispatch.'

    $entry = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $project 'PCFixer.ps1'), [ref]$null, [ref]$null)
    $actionDefinition = $entry.Find({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Invoke-PCFixerAction'
    }, $true)
    . ([scriptblock]::Create($actionDefinition.Extent.Text))
    $Json = $false
    $DriveLetter = ''
    Invoke-PCFixerAction -Name Integrity -SelectedSymptom '' 6>$null

    $script:fixtureSfcFinding = $true
    $rejectedFinding = $false
    try { Invoke-PCFixerAction -Name Integrity -SelectedSymptom '' 6>$null }
    catch {
        if ($_.Exception.Message -notlike '*Windows denetimi dikkat gerektiriyor*') { throw }
        $rejectedFinding = $true
    }
    Assert-PCFixerIntegration $rejectedFinding 'A zero-exit SFC finding must fail the Integrity CLI action.'
}
finally {
    foreach ($artifact in $artifacts) { [IO.File]::Delete($artifact) }
    [IO.Directory]::Delete($directory, $false)
}

# Windows PowerShell 5.1 reads BOM-less scripts with the ANSI code page, which corrupts Turkish text.
$withoutBom = @(Get-ChildItem -LiteralPath $project -Filter '*.ps1' -File -Recurse | Where-Object {
    $bytes = [IO.File]::ReadAllBytes($_.FullName)
    $hasBom = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
    -not $hasBom -and [Text.Encoding]::GetEncoding(28591).GetString($bytes) -cmatch '[^\x00-\x7F]'
} | ForEach-Object { $_.FullName.Substring($project.Length + 1) })
Assert-PCFixerIntegration ($withoutBom.Count -eq 0) ('Non-ASCII scripts must be saved as UTF-8 with BOM: ' + ($withoutBom -join ', '))

Write-Host 'Integration tests passed (CMD, dashboard widths, JSON, CSV comparison, scope check, NTFS round-trip and script encoding).'
