function Get-PCFixerPowerTrialPlan {
    $hardware = Get-PCFixerHardware
    if ($hardware.FormFactor -notin @('Desktop','Workstation') -or $hardware.Power.PowerLineStatus -ne 'Online') {
        throw 'Güç denemesi, priz gücü doğrulanmış bir masaüstü veya iş istasyonu gerektirir.'
    }
    $source = Get-PcfActivePowerPlan
    $supportedSources = @('a1841308-3541-4fab-bc81-f71556f20b4a','8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c')
    $target = '381b4222-f694-41f0-9685-ff5bb260df2e'
    if ($source -notin $supportedSources) { throw 'Deneme, Güç Tasarrufu veya Yüksek Performans planından Dengeli plana geçişi destekler.' }
    $powercfg = Join-Path ([Environment]::SystemDirectory) 'powercfg.exe'
    $available = & $powercfg /list
    if ($LASTEXITCODE -ne 0 -or ($available -join ' ') -notmatch [regex]::Escape($target)) {
        throw 'Dengeli plan Windows güç listesinde bulunamadı.'
    }
    @{ Kind = 'PowerPlan'; Before = $source; After = $target }
}

function Read-PCFixerTrialKey {
    param([Diagnostics.Stopwatch]$Watch, [int]$LimitSeconds, [ConsoleKey[]]$Allowed, [scriptblock]$OnStop)
    while ($Watch.Elapsed.TotalSeconds -lt $LimitSeconds) {
        if ([System.Windows.Forms.SystemInformation]::PowerStatus.PowerLineStatus -ne 'Online') { return [ConsoleKey]::Escape }
        if ([Console]::KeyAvailable) {
            $pressed = [Console]::ReadKey($true)
            if ($pressed.KeyChar -eq '0') {
                if ($OnStop) { $null = & $OnStop }
                return [ConsoleKey]::Escape
            }
            if ($pressed.Key -eq 'C' -and ($pressed.Modifiers -band [ConsoleModifiers]::Control)) { return [ConsoleKey]::Escape }
            $key = $pressed.Key
            if ($Allowed -contains $key) { return $key }
        }
        Start-Sleep -Milliseconds 150
    }
    return [ConsoleKey]::Escape
}

function Test-PCFixerPowerTrialTimeline {
    param([object[]]$Runs, [datetime]$StartedAt, [datetime]$AcceptedAt, [double]$AcceptedSeconds)
    if ($Runs.Count -ne 3) { return $false }
    $elapsedRequired = ($Runs | Measure-Object -Property DurationSeconds -Sum).Sum
    if ($AcceptedSeconds -lt $elapsedRequired -or $AcceptedAt -lt $StartedAt) { return $false }

    $previous = $StartedAt
    foreach ($run in ($Runs | Sort-Object LastWriteUtc)) {
        if ($run.CreatedUtc -lt $StartedAt -or $run.LastWriteUtc -lt $run.CreatedUtc -or
            $run.LastWriteUtc -gt $AcceptedAt -or ($run.LastWriteUtc - $previous).TotalSeconds + 0.5 -lt $run.DurationSeconds) {
            return $false
        }
        $previous = $run.LastWriteUtc
    }
    return $true
}

function Test-PCFixerPowerTrialQpcWindow {
    param([object[]]$Frames, [long]$StartedQpc, [long]$AcceptedQpc)
    if ($Frames.Count -ne 3 -or $AcceptedQpc -le $StartedQpc) { return $false }
    $previousEnd = $StartedQpc
    foreach ($frame in ($Frames | Sort-Object FirstPresentQpc)) {
        if ($frame.TimestampColumn -ne 'TimeInQPC' -or $frame.FirstPresentQpc -lt $previousEnd -or
            $frame.LastPresentQpc -le $frame.FirstPresentQpc -or $frame.LastPresentQpc -gt $AcceptedQpc) {
            return $false
        }
        $previousEnd = $frame.LastPresentQpc
    }
    return $true
}

function Read-PCFixerVerifiedTrialCaptures {
    param(
        [string[]]$Paths, [string[]]$TelemetryPaths, [hashtable]$Selector, [string]$WindowsBuild, [string]$RequiredPowerPlan,
        [datetime]$StartedAt, [datetime]$AcceptedAt, [double]$AcceptedSeconds, [long]$StartedQpc, [long]$AcceptedQpc
    )
    $lockedFiles = [Collections.Generic.List[object]]::new()
    $hash = [Security.Cryptography.SHA256]::Create()
    try {
        foreach ($path in $Paths) {
            $local = Resolve-PCFixerLocalDataFile -Path $path -Extension '.csv'
            $stream = [IO.File]::Open($local, 'Open', 'Read', 'Read')
            $lockedFiles.Add([pscustomobject]@{ Path = $local; Stream = $stream })
            if ($stream.Length -gt 32MB) { throw 'Güç denemesinde her yeni CSV en fazla 32 MiB olabilir.' }
        }
        $results = @(for ($index = 0; $index -lt $lockedFiles.Count; $index++) {
            $file = $lockedFiles[$index]
            $info = [IO.FileInfo]::new($file.Path)
            $run = Measure-PCFixerComparisonRun -Path $file.Path -Selector $Selector -TelemetryPath $TelemetryPaths[$index] `
                -WindowsBuild $WindowsBuild -RequiredPowerPlan $RequiredPowerPlan -NotBefore $StartedAt -NotAfter $AcceptedAt
            $sourceHash = [BitConverter]::ToString($hash.ComputeHash($file.Stream)).Replace('-', '')
            if ($sourceHash -cne $run.Frame.FileSha256) { throw 'CSV içeriği doğrulama sırasında değişti.' }
            [pscustomobject]@{
                CreatedUtc = $info.CreationTimeUtc
                LastWriteUtc = $info.LastWriteTimeUtc
                DurationSeconds = $run.Frame.MeasuredSeconds
                Run = $run
            }
        })
        if (-not (Test-PCFixerPowerTrialTimeline -Runs $results -StartedAt $StartedAt -AcceptedAt $AcceptedAt -AcceptedSeconds $AcceptedSeconds)) {
            throw 'Kayıtların ölçüm süresi ve dosya zamanları ardışık deneme koşullarını doğrulamıyor.'
        }
        if (-not (Test-PCFixerPowerTrialQpcWindow -Frames @($results.Run.Frame) -StartedQpc $StartedQpc -AcceptedQpc $AcceptedQpc)) {
            throw 'Sonraki kare kayıtları çakışıyor veya etkin güç denemesinin dışına çıkıyor.'
        }
        $results.Run
    }
    finally {
        foreach ($file in $lockedFiles) { $file.Stream.Dispose() }
        $hash.Dispose()
    }
}

function Invoke-PCFixerPowerTrial {
    param([string]$Manifest, [scriptblock]$OnStop, [string]$ComparisonPath)
    Assert-PCFixerWritableSession
    if ([Console]::IsInputRedirected) { throw 'Güç denemesi etkileşimli bir CMD oturumu gerektirir.' }
    $null = [Console]::KeyAvailable
    $options = Get-PCFixerComparisonOptions -Manifest $Manifest
    if ($options.BeforePath.Count -ne 3 -or $options.AfterPath.Count -ne 3 -or
        -not $options['Application'] -or $options['Format'] -ne 'PresentMon' -or $options['Metric'] -ne 'Presented') {
        throw 'Deneme için 3 önce ve 3 sonra yolu, Application, Format=PresentMon ve Metric=Presented gerekir.'
    }
    if (@($options['BeforeTelemetryPath'] | Where-Object { $_ }).Count -ne 3 -or
        @($options['AfterTelemetryPath'] | Where-Object { $_ }).Count -ne 3) {
        throw 'Güç denemesi için BeforeTelemetryPath ve AfterTelemetryPath alanlarında üçer GameBenchmark raporu gerekir.'
    }
    $seconds = Assert-PCFixerFrameContexts -BeforeContext $options.BeforeContext -AfterContext $options.AfterContext
    if ($seconds -lt 30 -or $seconds -gt 120) {
        throw 'Deneme başına planlanan ölçüm süresi 30 ile 120 saniye olmalıdır.'
    }
    $windowsBuild = [string](Get-PCFixerCompatibility).BuildNumber
    if ($options.BeforeContext.WindowsBuild -cne $windowsBuild -or $options.AfterContext.WindowsBuild -cne $windowsBuild) {
        throw "Bildirimin WindowsBuild alanı bu bilgisayarın derlemesiyle eşleşmelidir ($windowsBuild)."
    }
    $paths = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($path in @($options.BeforePath) + @($options.AfterPath)) {
        if ($path -notmatch '\A[A-Za-z]:\\[^:]+\.csv\z' -or
            $path -ne [IO.Path]::GetFullPath($path) -or -not $paths.Add($path) -or
            (New-Object IO.DriveInfo([IO.Path]::GetPathRoot($path))).DriveType -ne 'Fixed') {
            throw 'Her kayıt farklı bir yerel sabit disk CSV yolu kullanmalıdır. Tam ve normalleştirilmiş yol girin.'
        }
    }
    foreach ($path in $options.AfterPath) {
        $null = Resolve-PCFixerLocalDataFile -Path $path -Extension '.csv' -AllowMissingLeaf
        if (Test-Path -LiteralPath $path) { throw 'Sonra kayıtları önceden var olmamalıdır.' }
    }
    $options.AfterTelemetryPath = @(foreach ($path in $options.AfterTelemetryPath) {
        $local = Resolve-PCFixerLocalDataFile -Path $path -Extension '.json' -AllowMissingLeaf
        if ([IO.File]::Exists($local) -or -not $paths.Add($local)) { throw 'Sonra sayaç raporları için farklı, henüz oluşturulmamış JSON yolları gerekir.' }
        $local
    })
    if ($ComparisonPath) {
        $ComparisonPath = Resolve-PCFixerLocalDataFile -Path $ComparisonPath -Extension '.json' -AllowMissingLeaf
        if ([IO.File]::Exists($ComparisonPath) -or -not $paths.Add($ComparisonPath)) { throw 'Karşılaştırma raporu için kullanılmayan yeni bir JSON yolu seçin.' }
    }
    $beforeSelector = @{ Format = 'PresentMon'; Metric = 'Presented'; Application = $options.Application }
    $afterSelector = $beforeSelector.Clone()
    if ($options.ContainsKey('BeforeProcessId')) { $beforeSelector.ProcessId = $options.BeforeProcessId }
    if ($options.ContainsKey('BeforeSwapChain')) { $beforeSelector.SwapChain = $options.BeforeSwapChain }
    if ($options.ContainsKey('AfterProcessId')) { $afterSelector.ProcessId = $options.AfterProcessId }
    if ($options.ContainsKey('AfterSwapChain')) { $afterSelector.SwapChain = $options.AfterSwapChain }

    Write-PCFixerProgress 5 'Başlangıç kayıtlarının kare zaman çizgisi ve süreleri denetleniyor.'
    $step = Get-PCFixerPowerTrialPlan
    $baselineRuns = @(for ($index = 0; $index -lt $options.BeforePath.Count; $index++) {
        Measure-PCFixerComparisonRun -Path $options.BeforePath[$index] -Selector $beforeSelector -TelemetryPath $options.BeforeTelemetryPath[$index] `
            -WindowsBuild $windowsBuild -RequiredPowerPlan $step.Before
    })
    $baseline = @($baselineRuns.Frame)
    if (@($baseline.IntervalSha256 | Select-Object -Unique).Count -ne 3 -or
        @($baseline | Where-Object {
            -not $_.TimestampValidated -or $_.FrameIntervals -lt 1000 -or
            [Math]::Abs($_.MeasuredSeconds - $seconds) -gt 0.05 * $seconds
        }).Count -gt 0) { throw 'Başlangıç kayıtları deneme kanıt eşiğini karşılamıyor.' }
    $baselineTelemetry = @($baselineRuns.Telemetry)
    if ((Get-PCFixerBenchmarkThermalState $baselineTelemetry) -eq 'LimitObserved') {
        throw 'Başlangıç kayıtlarında GPU sıcaklık kısıtlaması görüldü.'
    }
    foreach ($run in $baselineTelemetry) {
        foreach ($metric in @('CpuPercent','GpuBusiestEnginePercent','AvailableRamMiB','DiskBytesPerSecond')) {
            if (@($run.Summary | Where-Object { $_.Metric -ceq $metric -and $_.Samples -ge 2 }).Count -ne 1) {
                throw 'Başlangıç raporlarında CPU, GPU, RAM veya disk sayaçları yetersiz.'
            }
        }
    }

    Write-Host 'Dengeli plan güç tüketimini ve frekans davranışını değiştirebilir. Süre dolarsa başlangıç planı geri yüklenir.' -ForegroundColor Yellow
    Write-Host 'Aynı oyun, rota, çözünürlük ve ayarları kullanın. Oyunu ve kayıt aracını ayrı bir normal oturumda çalıştırın.'
    if (-not (Read-PCFixerConfirmation 'Geri yükleme noktası oluşturup süreli denemeyi başlatmak ister misiniz?' -OnStop $OnStop)) { return }

    $verify = {
            $startedAt = [DateTime]::UtcNow
            $startedQpc = [Diagnostics.Stopwatch]::GetTimestamp()
            $timer = [Diagnostics.Stopwatch]::StartNew()
            $limit = [int][Math]::Ceiling(3 * ($seconds + 15) + 90)
            $ready = @()
            $readyReports = @()
            Write-PCFixerProgress 35 "Dengeli plan etkin. Kayıtları tamamlamak için $limit saniyeniz var."
            foreach ($path in $options.AfterPath) { Write-Host ("Kayıt hedefi {0}" -f $path) }
            foreach ($path in $options.AfterTelemetryPath) { Write-Host ("Sayaç raporu hedefi {0}" -f $path) }
            Write-Host 'Üç CSV ve üç GameBenchmark JSON raporu hazır olduğunda Enter. Geri almak için Esc veya 0.'
            while ($timer.Elapsed.TotalSeconds -lt $limit) {
                if ((Read-PCFixerTrialKey -Watch $timer -LimitSeconds $limit -Allowed @('Enter','Escape') -OnStop $OnStop) -eq 'Escape') { return $false }
                $acceptedSeconds = $timer.Elapsed.TotalSeconds
                $acceptedAt = [DateTime]::UtcNow
                $acceptedQpc = [Diagnostics.Stopwatch]::GetTimestamp()
                $ready = @(foreach ($path in $options.AfterPath) {
                    $local = Resolve-PCFixerLocalDataFile -Path $path -Extension '.csv' -AllowMissingLeaf
                    if ([IO.File]::Exists($local)) { $local }
                })
                $readyReports = @($options.AfterTelemetryPath | Where-Object { [IO.File]::Exists($_) })
                if ($ready.Count -eq 3 -and $readyReports.Count -eq 3) { break }
                Write-Host 'Kayıt ve sayaç dosyaları tamamlandığında Enter.'
            }
            if ($ready.Count -ne 3 -or $readyReports.Count -ne 3 -or $acceptedSeconds -ge $limit) { return $false }
            $candidate = @{
                Paths = $ready; TelemetryPaths = $readyReports; Selector = $afterSelector
                WindowsBuild = $windowsBuild; RequiredPowerPlan = $step.After
                StartedAt = $startedAt; AcceptedAt = $acceptedAt; AcceptedSeconds = $acceptedSeconds
                StartedQpc = $startedQpc; AcceptedQpc = $acceptedQpc
            }
            $post = @(Read-PCFixerVerifiedTrialCaptures @candidate)
            $comparison = Compare-PCFixerFrameMeasurements -Before $baseline -After @($post.Frame) -BeforeContext $options.BeforeContext -AfterContext $options.AfterContext
            Add-PCFixerGamingTelemetryComparison $comparison $baselineTelemetry @($post.Telemetry)
            Show-PCFixerComparison $comparison
            if ($ComparisonPath) { Export-PCFixerGamingJson -Report $comparison -Path $ComparisonPath }
            if (-not $comparison.EvidencePassed -or $timer.Elapsed.TotalSeconds -ge $limit -or
                (Get-PcfActivePowerPlan) -ne $step.After -or (Get-PCFixerPowerAssessment).PowerLineStatus -ne 'Online') {
                return $false
            }
            for ($queued = 0; [Console]::KeyAvailable; $queued++) {
                if ($queued -ge 64) { return $false }
                $key = [Console]::ReadKey($true)
                if ($key.KeyChar -eq '0' -and $OnStop) { $null = & $OnStop }
                if ($key.KeyChar -eq '0' -or $key.Key -eq 'Escape' -or ($key.Key -eq 'C' -and ($key.Modifiers -band [ConsoleModifiers]::Control))) {
                    return $false
                }
            }
            Write-Host 'Dengeli planı saklamak için 20 saniye içinde K tuşuna basın. Esc önceki planı geri yükler.'
            $decision = [Diagnostics.Stopwatch]::StartNew()
            return (Read-PCFixerTrialKey -Watch $decision -LimitSeconds 20 -Allowed @('K','Escape') -OnStop $OnStop) -eq 'K' -and
                (Get-PcfActivePowerPlan) -eq $step.After -and (Get-PCFixerPowerAssessment).PowerLineStatus -eq 'Online'
    }

    $originalControlCMode = [Console]::TreatControlCAsInput
    [Console]::TreatControlCAsInput = $true
    try {
        Use-PcfTransactionStore -Action {
            param($Store)
            Initialize-PCFixerLogCompression -PrivateDirectory $Store.Root
            $null = Get-PCFixerPowerTrialPlan
            Write-PCFixerProgress 20 'Geri yükleme noktası ve özgün güç planı doğrulanıyor.'
            Invoke-PcfTransaction $Store -Description 'Dengeli güç planı oyun performansı denemesi' -Steps @($step) -Preflight ${function:Assert-PCFixerNewChangePreflight} -Verify $verify
            Write-PCFixerProgress 100 'Ölçüm eşiği ve kullanıcı onayı doğrulandı. İşlem günlüğü saklandı.'
        }
    }
    finally { [Console]::TreatControlCAsInput = $originalControlCMode }
}
