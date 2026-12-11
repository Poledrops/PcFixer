Set-StrictMode -Version 2.0

function Get-PCFixerCbsDirectory {
    Join-Path ([Environment]::GetFolderPath([Environment+SpecialFolder]::Windows)) 'Logs\CBS'
}

function Get-PCFixerCleanupPreview {
    $directory = Get-PCFixerCbsDirectory
    $pattern = '\ACbsPersist_[0-9]{14}\.log\z'
    $limit = [DateTime]::UtcNow.AddDays(-30)
    $excluded = [IO.FileAttributes]::ReparsePoint -bor [IO.FileAttributes]::Encrypted -bor
        [IO.FileAttributes]::Offline -bor [IO.FileAttributes]::SparseFile -bor
        [IO.FileAttributes]::Compressed -bor [IO.FileAttributes]::System
    try {
        $root = [Environment]::GetFolderPath([Environment+SpecialFolder]::Windows)
        $drive = New-Object IO.DriveInfo([IO.Path]::GetPathRoot($root))
        if ($drive.DriveType -ne 'Fixed' -or $drive.DriveFormat -ne 'NTFS') {
            throw 'Temizlik için yerel, sabit bir NTFS sistem birimi gerekir.'
        }
        foreach ($path in @($root, (Join-Path $root 'Logs'), $directory)) {
            $item = Get-Item -LiteralPath $path -Force -ErrorAction Stop
            if (-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                throw 'Windows günlük klasörü doğrulanamadı.'
            }
        }
        $files = @(
            Get-ChildItem -LiteralPath $directory -Filter 'CbsPersist_*.log' -File -Force -ErrorAction Stop |
                Where-Object {
                    $_.Name -match $pattern -and $_.LastWriteTimeUtc -le $limit -and
                    $_.Length -ge 1MB -and $_.Length -le 256MB -and -not ($_.Attributes -band $excluded)
                } |
                Sort-Object LastWriteTimeUtc |
                Select-Object -First 8 Name, Length, LastWriteTimeUtc
        )
        [pscustomobject]@{ Available = $true; Candidates = $files; Count = $files.Count; Detail = '' }
    }
    catch {
        [pscustomobject]@{ Available = $false; Candidates = @(); Count = 0; Detail = $_.Exception.Message }
    }
}

function Initialize-PCFixerLogCompression {
    param([Parameter(Mandatory)][string]$PrivateDirectory)
    if ('PCFixer.CbsLogCompression' -as [type]) { return }

    # The caller supplies the validated, exclusively locked, administrator-only journal directory.
    $source = Join-Path (Split-Path -Parent $PSScriptRoot) 'Native\CbsLogCompression.cs'
    $provider = New-Object Microsoft.CSharp.CSharpCodeProvider
    $compiler = New-Object System.CodeDom.Compiler.CompilerParameters
    $compiler.TempFiles = New-Object System.CodeDom.Compiler.TempFileCollection($PrivateDirectory, $false)
    $compiler.GenerateInMemory = $true
    $compiler.TreatWarningsAsErrors = $true
    $compiler.CompilerOptions = '/noconfig /optimize+'
    [void]$compiler.ReferencedAssemblies.Add('System.dll')
    [void]$compiler.ReferencedAssemblies.Add('System.Core.dll')
    try {
        $compiled = $provider.CompileAssemblyFromSource($compiler, [string[]]@([IO.File]::ReadAllText($source)))
        if ($compiled.Errors.HasErrors) { throw ($compiled.Errors | Out-String) }
        [void]$compiled.CompiledAssembly
    }
    finally {
        $compiler.TempFiles.Dispose()
        $provider.Dispose()
    }
}

function New-PCFixerLogCompressionStep {
    param([Parameter(Mandatory)][string]$Name)
    if ($Name -notmatch '\ACbsPersist_[0-9]{14}\.log\z') { throw 'Geçersiz CBS günlük adı.' }
    $path = Join-Path (Get-PCFixerCbsDirectory) $Name
    $file = [PCFixer.CbsLogCompression]::Inspect($path)
    if ($file.Compressed -or $file.Allocation -le 0) { throw 'Dosya zaten sıkıştırılmış veya ayırımı doğrulanamadı.' }
    @{
        Kind = 'CompressWindowsLog'
        Path = $path
        Identity = $file.Identity
        Length = $file.Length
        LastWriteTicks = $file.LastWriteTicks
        Allocation = $file.Allocation
    }
}

function Assert-PCFixerLogCompressionStep {
    param([Parameter(Mandatory)]$Step)
    $file = [PCFixer.CbsLogCompression]::Inspect($Step.Path)
    if ($file.Compressed -or $file.Identity -cne $Step.Identity -or
        $file.Length -ne $Step.Length -or $file.LastWriteTicks -ne $Step.LastWriteTicks -or
        $file.Allocation -ne $Step.Allocation) {
        throw 'Windows günlüğü, önizlemeden sonra değişti. İşlem uygulanamaz.'
    }
}

function Invoke-PCFixerLogCompressionStep {
    param([Parameter(Mandatory)]$Step, [switch]$Undo, [scriptblock]$MarkAttempt)
    $beforeWrite = $null
    if (-not $Undo) { $beforeWrite = [Action]$MarkAttempt }
    $result = [PCFixer.CbsLogCompression]::Change(
        $Step.Path, $Step.Identity, $Step.Length, $Step.LastWriteTicks, $Step.Allocation, $Undo.IsPresent, $beforeWrite)
    if ($Undo -and $null -eq $result) {
        return 'Retired'
    }
    if (-not $Undo) {
        Write-Host ('NTFS dosya ayırımında kazanılan alan: {0:N0} bayt' -f ($Step.Allocation - $result.Allocation))
    }
}

function Invoke-PCFixerSystemCheck {
    param(
        [Parameter(Mandatory)][ValidateSet('Integrity','ComponentStore','Disk','DiskOptimization')][string]$Check,
        [ValidatePattern('\A[A-Za-z]\z')][string]$DriveLetter,
        [scriptblock]$StopRequested,
        [switch]$QuietProgress
    )
    $compatibility = Get-PCFixerCompatibility
    if (-not $compatibility.IsSupported -or -not $compatibility.IsAdministrator) {
        throw 'Bu tarama için desteklenen Windows istemcisi ve yönetici CMD oturumu gerekir.'
    }

    switch ($Check) {
        'Integrity' {
            $stages = @(
                @{ Tool = 'dism.exe'; Flags = '/English /Online /Cleanup-Image /ScanHealth'; Name = 'DISM bileşen bütünlüğü' }
                @{ Tool = 'dism.exe'; Flags = '/English /Online /Cleanup-Image /CheckHealth'; Name = 'DISM onarılabilirlik durumu' }
                @{ Tool = 'sfc.exe'; Flags = '/verifyonly'; Name = 'SFC korumalı sistem dosyaları' }
            )
        }
        'ComponentStore' {
            $stages = @(
                @{ Tool = 'dism.exe'; Flags = '/English /Online /Cleanup-Image /AnalyzeComponentStore'; Name = 'Bileşen deposu analizi' }
            )
        }
        default {
            if ([string]::IsNullOrWhiteSpace($DriveLetter)) {
                $DriveLetter = [IO.Path]::GetPathRoot([Environment]::SystemDirectory).Substring(0, 1)
            }
            $drive = New-Object IO.DriveInfo("${DriveLetter}:\")
            if (-not $drive.IsReady -or $drive.DriveType -ne 'Fixed' -or $drive.DriveFormat -ne 'NTFS') {
                throw 'Tarama için hazır, yerel ve sabit bir NTFS birimi gerekir.'
            }
            if ($Check -eq 'Disk') {
                $stages = @(@{ Tool = 'chkdsk.exe'; Flags = "${DriveLetter}:"; Name = 'CHKDSK salt okunur birim denetimi' })
            }
            else {
                $volumes = @((Get-PCFixerDiskAssessment).Volumes | Where-Object { $_.DriveLetter -eq $DriveLetter -and $_.CanAnalyze })
                if ($volumes.Count -ne 1) { throw 'Depolama türü ve birim sağlığı doğrulanamadı.' }
                $stages = @(@{ Tool = 'defrag.exe'; Flags = "${DriveLetter}: /A /U /V"; Name = 'Windows birim optimizasyon analizi' })
            }
        }
    }

    for ($index = 0; $index -lt $stages.Count; $index++) {
        if ($StopRequested -and (& $StopRequested)) { return }
        $stage = $stages[$index]
        if ($QuietProgress) { Write-Host $stage.Name -ForegroundColor Cyan }
        else { Write-PCFixerProgress -Percent ([int](100 * $index / $stages.Count)) -Stage $stage.Name }
        $result = Invoke-PCFixerNative -Tool $stage.Tool -Arguments $stage.Flags -Stage $stage.Name -OnPoll $StopRequested
        $result
        if ($result.State -eq 'TimedOut') { return }
    }
    if (-not $QuietProgress) {
        Write-PCFixerProgress -Percent 100 -Stage 'Tarama adımları tamamlandı. Sonuçlar komut çıktısında.'
    }
}

function Get-PCFixerNativeCheckResult {
    param([string]$Tool, [string]$Arguments, [string]$Stage, $ExitCode, [string]$Output)

    $volume = if ($Arguments -match '\A([A-Z]:)(\s|\z)') { $Matches[1].ToUpperInvariant() } else { $null }
    $state = 'Error'
    $detail = 'Windows aracı taramayı tamamlayamadı.'
    $next = 'Yönetici CMD oturumunda aynı denetimi yeniden çalıştırıp Windows çıktısını inceleyin.'
    if ($null -eq $ExitCode) {
        $detail = 'Windows aracı başlatılamadı veya sonucu okunamadı.'
    }
    elseif ($Tool -eq 'chkdsk.exe') {
        switch ($ExitCode) {
            0 { $state = 'Clear'; $detail = 'Dosya sistemi hatası bildirilmedi.'; $next = '' }
            1 { $state = 'Finding'; $detail = 'CHKDSK hata bulunduğunu bildirdi.' }
            2 { $state = 'Finding'; $detail = 'CHKDSK dosya sistemi temizliğiyle ilgili sonuç bildirdi.' }
            3 { $detail = 'Birim denetlenemedi veya salt okunur denetimde hatalar giderilemedi.' }
        }
        if ($ExitCode -ne 0) { $next = 'Önemli dosyaların yedeğini doğrulayın ve ilgili birimin CHKDSK çıktısını inceleyin.' }
    }
    elseif ($Tool -eq 'sfc.exe' -and $Output -match 'found (?:integrity violations|corrupt files)|(?:bütünlük ihlallerini|bütünlük ihlalleri|bozuk dosyalar) buldu') {
        $state = 'Finding'; $detail = 'SFC korunan sistem dosyalarında bütünlük sorunu bildirdi.'
        $next = 'Windows Sistem Dosyası Denetleyicisi onarım adımlarını inceleyin.'
    }
    elseif ($ExitCode -eq 0) {
        $state = 'Unknown'
        $detail = 'Araç tamamlandı. Sonuç iletisi doğrulanamadı.'
        if ($Tool -eq 'sfc.exe') {
            switch -Regex ($Output) {
                'did not find any integrity violations|herhangi bir bütünlük ihlali bulmadı' {
                    $state = 'Clear'; $detail = 'Korunan sistem dosyalarında bütünlük ihlali bildirilmedi.'; $next = ''; break
                }
                'could not perform the requested operation|istenen işlemi gerçekleştiremedi' {
                    $state = 'Error'; $detail = 'SFC doğrulamayı tamamlayamadı.'; break
                }
            }
        }
        elseif ($Arguments -match '/AnalyzeComponentStore\z') {
            if ($Output -match '(?im)^\s*Component Store Cleanup Recommended\s*:\s*(Yes|No)\s*$') {
                $state = 'Completed'; $next = ''
                $detail = if ($Matches[1] -eq 'Yes') { 'DISM bileşen deposu temizliği önerdi.' } else { 'DISM bileşen deposu temizliği önermedi.' }
                if ($Matches[1] -eq 'Yes') { $next = 'Windows Depolama ayarlarında sistem dosyası temizliği seçeneklerini inceleyin.' }
            }
        }
        elseif ($Tool -eq 'dism.exe') {
            switch -Regex ($Output) {
                'no component store corruption detected' {
                    $state = 'Clear'; $detail = 'DISM bileşen deposunda bozulma bildirmedi.'; $next = ''; break
                }
                'component store is (not repairable|repairable)|the component store has been corrupted' {
                    $state = 'Finding'
                    $detail = if ($Matches[1] -eq 'not repairable') { 'DISM bileşen deposunun onarılamaz durumda olduğunu bildirdi.' }
                        elseif ($Matches[1] -eq 'repairable') { 'DISM bileşen deposunun onarılabilir durumda olduğunu bildirdi.' }
                        else { 'DISM bileşen deposunda bozulma bildirdi.' }
                    $next = 'Windows DISM sistem görüntüsü onarım adımlarını inceleyin.'; break
                }
            }
        }
        else {
            $state = 'Completed'; $detail = 'Windows birim optimizasyon analizini tamamladı.'
            $next = 'Windows Sürücüleri İyileştir ekranında birimin durumunu inceleyin.'
        }
    }
    $status = @{ Clear = 'Sorun bildirilmedi'; Completed = 'Tamamlandı'; Finding = 'Bulgu'; Unknown = 'Eksik ölçüm'; Error = 'Hata' }
    [pscustomobject]@{ Stage = $Stage; Tool = $Tool; Volume = $volume; ExitCode = $ExitCode; State = $state; Status = $status[$state]; Detail = $detail; NextStep = $next }
}

function Invoke-PCFixerNative {
    param([string]$Tool, [string]$Arguments, [string]$Stage, [scriptblock]$OnPoll,
        [ValidateRange(100,7200000)][int]$TimeoutMilliseconds = 7200000, [Text.Encoding]$StreamEncoding)
    # sfc.exe yönlendirilmiş çıktıyı UTF-16LE yazar. Konsol kod sayfasıyla okunursa Türkçe
    # karakterler bozulur ve sonuç iletisi tanınmaz.
    if (-not $StreamEncoding -and $Tool -eq 'sfc.exe') { $StreamEncoding = [Text.Encoding]::Unicode }
    $path = Join-Path ([Environment]::SystemDirectory) $Tool
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = $path
    $info.Arguments = $Arguments
    $info.UseShellExecute = $false
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    if ($StreamEncoding) {
        $info.StandardOutputEncoding = $StreamEncoding
        $info.StandardErrorEncoding = $StreamEncoding
    }
    $info.WorkingDirectory = [Environment]::SystemDirectory
    $process = $null
    $exitCode = $null
    $recent = [Collections.Generic.Queue[string]]::new()
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $nextProgress = 30
    $wait = {
        if ($OnPoll -and (& $OnPoll)) { $OnPoll = $null }
        if ($timer.Elapsed.TotalSeconds -ge $nextProgress) {
            Write-Host ('{0} | Windows aracı bekleniyor | {1:N0} saniye' -f $Stage,$timer.Elapsed.TotalSeconds) -ForegroundColor Cyan
        }
    }
    $timedOut = $false
    try {
        $process = [Diagnostics.Process]::Start($info)
        $process.StandardInput.Close()
        $readers = @($process.StandardOutput, $process.StandardError)
        # DISM ilerleme çubuğunu "\r[=== 97.9% ===]" biçiminde, satır sonu olmadan yeniler.
        # ReadLineAsync "\r" gördüğünde sonraki karakteri beklediği için son güncelleme (örn. %100)
        # DISM sonraki çıktıyı verene kadar tutulur ve ekranda eski yüzde takılı görünür.
        # Bu yüzden karakterler okunur ve "\r" veya "\n" görülür görülmez satır bildirilir.
        $buffers = @((New-Object char[] 4096), (New-Object char[] 4096))
        $partial = @((New-Object Text.StringBuilder), (New-Object Text.StringBuilder))
        $lastData = @(0, 0)
        $pending = @($readers[0].ReadAsync($buffers[0], 0, 4096), $readers[1].ReadAsync($buffers[1], 0, 4096))
        while (($pending[0] -or $pending[1]) -and $timer.ElapsedMilliseconds -lt $TimeoutMilliseconds) {
            . $wait
            if ($timer.Elapsed.TotalSeconds -ge $nextProgress) { $nextProgress += 30 }
            $active = [Threading.Tasks.Task[]]@($pending | Where-Object { $null -ne $_ })
            $ready = [Threading.Tasks.Task]::WaitAny($active, 100)
            $lines = [Collections.Generic.List[string]]::new()
            if ($ready -lt 0) {
                # Çubuk "\r" ile başlıyor ve satır sonu yoksa son güncelleme bir sonraki çıktıya kadar
                # beklemesin: çıktı 300 ms durulursa eldeki parça da bildirilir.
                foreach ($stream in 0..1) {
                    if ($partial[$stream].Length -and ($timer.ElapsedMilliseconds - $lastData[$stream]) -ge 300) {
                        $lines.Add($partial[$stream].ToString()); $null = $partial[$stream].Clear()
                    }
                }
            }
            else {
                $index = [Array]::IndexOf($pending, $active[$ready])
                $count = $pending[$index].GetAwaiter().GetResult()
                $lastData[$index] = $timer.ElapsedMilliseconds
                if ($count -le 0) {
                    $pending[$index] = $null
                    if ($partial[$index].Length) { $lines.Add($partial[$index].ToString()); $null = $partial[$index].Clear() }
                }
                else {
                    $pending[$index] = $readers[$index].ReadAsync($buffers[$index], 0, 4096)
                    foreach ($char in $buffers[$index][0..($count - 1)]) {
                        if ($char -eq "`r" -or $char -eq "`n") {
                            if ($partial[$index].Length) { $lines.Add($partial[$index].ToString()); $null = $partial[$index].Clear() }
                        }
                        else { $null = $partial[$index].Append($char) }
                    }
                }
            }
            foreach ($line in $lines) {
                $line = $line.Replace([string][char]0, '').Trim()
                if (-not $line) { continue }
                Write-Host $line
                if (-not $line.StartsWith('[')) {
                    if ($recent.Count -eq 32) { $null = $recent.Dequeue() }
                    $recent.Enqueue($line)
                }
            }
        }
        while ($timer.ElapsedMilliseconds -lt $TimeoutMilliseconds -and -not $process.WaitForExit(100)) {
            . $wait
            if ($timer.Elapsed.TotalSeconds -ge $nextProgress) { $nextProgress += 30 }
        }
        $timedOut = $null -ne $pending[0] -or $null -ne $pending[1] -or -not $process.HasExited
        if ($timedOut) {
            try {
                if (-not $process.HasExited) {
                    $process.Kill()
                    $null = $process.WaitForExit(5000)
                }
            }
            catch { Write-Host ('Windows aracı kapatılamadı: {0}' -f $_.Exception.Message) -ForegroundColor Yellow }
        }
        else { $exitCode = $process.ExitCode }
    }
    catch { Write-Host $_.Exception.Message -ForegroundColor Yellow }
    finally { if ($process) { $process.Dispose() } }

    $result = Get-PCFixerNativeCheckResult -Tool $Tool -Arguments $Arguments -Stage $Stage -ExitCode $exitCode -Output ($recent -join "`n")
    if ($timedOut) {
        $result.State = 'TimedOut'
        $result.Status = 'Zaman aşımı'
        $result.Detail = 'Windows aracı zaman sınırı içinde doğrulanmış bir sonuç vermedi.'
        $result.NextStep = 'Windows aracının sonlandığını doğrulayıp denetimi ayrı bir oturumda yeniden çalıştırın.'
    }
    $result | Add-Member -NotePropertyName ElapsedSeconds -NotePropertyValue ([Math]::Round($timer.Elapsed.TotalSeconds, 2))
    Write-Host ('{0} | kod {1} | {2}' -f $Stage, $exitCode, $result.Detail)
    $result
}
