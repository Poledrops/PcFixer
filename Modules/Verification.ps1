function Invoke-PCFixerVerificationChild {
    param(
        [Parameter(Mandatory)][string]$ScriptPath,
        [string]$Arguments,
        [ValidateRange(1000,180000)][int]$TimeoutMilliseconds = 90000
    )

    $timer = [Diagnostics.Stopwatch]::StartNew()
    $state = 'Failed'
    $exitCode = $null
    $output = $null
    $process = $null
    $detail = $null
    try {
        $info = [Diagnostics.ProcessStartInfo]::new()
        $info.FileName = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
        $info.Arguments = ('-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}" {1}' -f $ScriptPath, $Arguments)
        $info.WorkingDirectory = Split-Path -Parent $ScriptPath
        $info.UseShellExecute = $false
        $info.CreateNoWindow = $true
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        $process = [Diagnostics.Process]::Start($info)

        $standardOutput = $process.StandardOutput.ReadToEndAsync()
        $standardError = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit($TimeoutMilliseconds)) {
            $state = 'TimedOut'
            $detail = 'Alt işlem zaman sınırında tamamlanmadı.'
            if (-not $process.HasExited) { $process.Kill() }
            $null = $process.WaitForExit(3000)
        }
        elseif (-not [Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]@($standardOutput,$standardError), 3000)) {
            $detail = 'Alt işlemin çıktısı zamanında kapatılmadı.'
        }
        else {
            $exitCode = $process.ExitCode
            $output = $standardOutput.Result
            if ($exitCode -eq 0) { $state = 'Passed' }
            else {
                $detail = $standardError.Result.Trim()
                if (-not $detail) { $detail = 'Alt işlem sıfır dışı çıkış kodu döndürdü.' }
                elseif ($detail.Length -gt 2000) { $detail = $detail.Substring(0, 2000) + '…' }
            }
        }
    }
    catch {
        if (-not $detail) { $detail = 'Alt işlem başlatılamadı veya sonucu okunamadı.' }
    }
    finally {
        if ($null -ne $process) { $process.Dispose() }
        $timer.Stop()
    }

    [pscustomobject]@{
        Status = $state
        ExitCode = $exitCode
        Seconds = [Math]::Round($timer.Elapsed.TotalSeconds, 2)
        Detail = $detail
        Output = $output
    }
}

function Invoke-PCFixerVerification {
    param([scriptblock]$Progress)

    $compat = Get-PCFixerCompatibility
    if ($compat.IsAdministrator) { throw 'Test paketini standart CMD oturumunda çalıştırın.' }
    $project = Split-Path -Parent $PSScriptRoot
    $suites = @('Assessment','Health','StorageHealth','Performance','ProcessTrace','Gaming','DisplayRefresh','Transactions','Drivers','Battery','ReportExport','PdfReport','History','AutomaticMaintenance','NativeProgress','Ai','Troubleshoot','Integration','Verification')
    $liveActions = @('FullAudit','Performance','Gaming')
    $stages = $suites.Count + $liveActions.Count
    $step = 0
    $testDirectory = Join-Path $project 'Tests'

    $tests = @(foreach ($suite in $suites) {
        if ($Progress) { $null = & $Progress ([int][Math]::Floor(100.0 * $step / $stages)) ("Test | {0}" -f $suite) }
        $step++
        $file = Join-Path $testDirectory ("{0}.Tests.ps1" -f $suite)
        if (-not [IO.File]::Exists($file)) {
            [pscustomobject]@{ Test = $suite; Status = 'Missing'; ExitCode = $null; Seconds = $null; Detail = 'Test dosyası eksik.' }
            continue
        }
        $run = Invoke-PCFixerVerificationChild -ScriptPath $file
        [pscustomobject]@{ Test = $suite; Status = $run.Status; ExitCode = $run.ExitCode; Seconds = $run.Seconds; Detail = $run.Detail }
    })

    $live = @(foreach ($action in $liveActions) {
        if ($Progress) { $null = & $Progress ([int][Math]::Floor(100.0 * $step / $stages)) ("Canlı kontrol | {0}" -f $action) }
        $step++
        $run = Invoke-PCFixerVerificationChild -ScriptPath (Join-Path $project 'PCFixer.ps1') -Arguments ("-Action {0} -Json" -f $action)
        $status = $run.Status
        $detail = $run.Detail
        $observed = $null
        if ($status -eq 'Passed') {
            try {
                $report = ConvertFrom-Json -InputObject $run.Output -ErrorAction Stop
                if ($action -eq 'FullAudit') {
                    if ($null -eq $report.Health -or $null -eq $report.StorageHealth -or $null -eq $report.Profile) { throw 'Schema' }
                    $observed = [pscustomobject]@{
                        Defender = $report.Health.Defender.Availability
                        Firewall = $report.Health.Firewall.Availability
                        Events = $report.Health.Reliability.Availability
                        WindowsUpdateRestart = $report.Health.WindowsUpdate.State
                        PhysicalDisks = $report.StorageHealth.PhysicalDisks.InventoryState
                        BitLocker = $report.StorageHealth.BitLocker.SourceState
                        SystemRestore = $report.StorageHealth.SystemRestore.SourceState
                    }
                    if (@($observed.PSObject.Properties.Value) -contains 'Unavailable' -or
                        @($observed.PSObject.Properties.Value) -contains 'Partial' -or
                        @($observed.PSObject.Properties.Value) -contains 'Unknown') { $status = 'Partial' }
                }
                elseif ($action -eq 'Gaming') {
                    if ($null -eq $report.Graphics -or $null -eq $report.Thermal -or @($report.Summary).Count -lt 4) { throw 'Schema' }
                    $missing = @($report.UnavailableCounters)
                    $observed = [pscustomobject]@{
                        Direct3D = $(if ($report.Graphics.Direct3DDefaultAdapter) { 'Observed' } else { 'Unavailable' })
                        Vulkan = $report.Graphics.Vulkan.State
                        HardwareScheduling = $report.Graphics.HagsEffectiveState
                        Thermal = $report.Thermal.State
                        UnavailableCounters = $missing
                    }
                    if ($missing.Count -or $observed.Direct3D -eq 'Unavailable' -or $observed.Vulkan -ne 'Observed' -or $observed.Thermal -eq 'Unavailable') {
                        $status = 'Partial'
                    }
                }
                else {
                    if ($null -eq $report.Samples -or @($report.Samples).Count -lt 2) { throw 'Schema' }
                    $missing = @($report.UnavailableCounters)
                    $observed = [pscustomobject]@{ Samples = @($report.Samples).Count; UnavailableCounters = $missing }
                    if ($missing.Count -gt 0) { $status = 'Partial' }
                }
            }
            catch {
                $status = 'Failed'
                $detail = 'Canlı raporun JSON yapısı doğrulanamadı.'
            }
        }
        [pscustomobject]@{ Check = $action; Status = $status; Seconds = $run.Seconds; Detail = $detail; Observed = $observed }
    })

    $totalPassed = @($tests | Where-Object { $_.Status -eq 'Passed' }).Count
    $result = 'Passed'
    if ($totalPassed -ne $suites.Count -or @($live | Where-Object { $_.Status -notin @('Passed','Partial') }).Count -gt 0) { $result = 'Failed' }
    elseif (@($live | Where-Object { $_.Status -eq 'Partial' }).Count -gt 0) { $result = 'Partial' }
    if ($Progress) { $null = & $Progress 100 'Doğrulama tamamlandı.' }

    [pscustomobject]@{
        TimestampUtc = [DateTime]::UtcNow.ToString('o')
        Windows = $compat.WindowsFamily
        Build = $compat.BuildNumber
        PowerShell = $compat.PowerShellVersion
        Status = $result
        TestsPassed = $totalPassed
        TestsTotal = $suites.Count
        Tests = $tests
        LiveChecks = $live
        OtherWindowsVersionTested = $false
        AdministratorChangesTested = $false
        LiveGameFpsTested = $false
    }
}
