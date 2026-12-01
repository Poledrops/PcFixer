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
        Invoke-PCFixerNative -Tool $stage.Tool -Arguments $stage.Flags -Stage $stage.Name
    }
    if (-not $QuietProgress) {
        Write-PCFixerProgress -Percent 100 -Stage 'Tarama adımları tamamlandı. Sonuçlar komut çıktısında.'
    }
}

function Invoke-PCFixerNative {
    param([string]$Tool, [string]$Arguments, [string]$Stage)
    $path = Join-Path ([Environment]::SystemDirectory) $Tool
    if (-not [IO.File]::Exists($path)) { throw "Windows aracı bulunamadı: $Tool" }
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = $path
    $info.Arguments = $Arguments
    $info.UseShellExecute = $false
    $info.RedirectStandardInput = $true
    $info.WorkingDirectory = [Environment]::SystemDirectory
    $process = [Diagnostics.Process]::Start($info)
    try {
        $process.StandardInput.Close()
        $process.WaitForExit()
        $exitCode = $process.ExitCode
    }
    finally { $process.Dispose() }

    $status = 'Araç çıktısını inceleyin.'
    if ($exitCode -ne 0) { $status = 'Sıfır dışı çıkış. Ayrıntı için Windows çıktısını inceleyin.' }
    Write-Host ("{0} | kod {1} | {2}" -f $Stage, $exitCode, $status)
    [pscustomobject]@{ Stage = $Stage; Tool = $Tool; ExitCode = $exitCode; Status = $status }
}
