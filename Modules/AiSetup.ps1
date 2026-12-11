# Local AI setup: system check, model package, private Python runtime and offline verification.
$script:PCFixerAiModelPage = 'https://www.bilge.gov.tr/acik-modellerimiz/'
$script:PCFixerAiModelLink = 'https://www.bilge.gov.tr/api/indir/vujf55Yt11HKDyCHMBV7ERFPKGwogASnA69wQJpLwr4?dil=tr'
$script:PCFixerAiPythonVersion = '3.12.10'
$script:PCFixerAiTorchVersion = '2.7.1'
$script:PCFixerAiDefaultTransformers = '4.57.1'
$script:PCFixerAiWorker = Join-Path (Split-Path -Parent $PSScriptRoot) 'Native\AiEmbed.py'

function Get-PCFixerAiRoot {
    $base = [Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)
    if (-not $base) { throw 'LocalAppData konumu bulunamadı.' }
    Join-Path (Join-Path $base 'PCFixer') 'AI'
}

function Get-PCFixerAiSystemInfo {
    param([string]$Root = (Get-PCFixerAiRoot))

    $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
    $architecture = $env:PROCESSOR_ARCHITECTURE
    if ($env:PROCESSOR_ARCHITEW6432) { $architecture = $env:PROCESSOR_ARCHITEW6432 }
    $drive = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($Root))
    $gpus = @()
    try { $gpus = @(Get-CimInstance -ClassName Win32_VideoController -ErrorAction Stop | ForEach-Object { [string]$_.Name }) }
    catch { }
    $nvidiaMemory = 0
    $nvidiaDriver = 0.0
    $smi = Join-Path ([Environment]::SystemDirectory) 'nvidia-smi.exe'
    if ([IO.File]::Exists($smi)) {
        try {
            $line = @(& $smi --query-gpu=memory.total,driver_version --format=csv,noheader,nounits)[0]
            $parts = ([string]$line).Split(',')
            $nvidiaMemory = [int]$parts[0].Trim()
            $nvidiaDriver = [double]::Parse((($parts[1].Trim().Split('.') | Select-Object -First 2) -join '.'), [Globalization.CultureInfo]::InvariantCulture)
        }
        catch { }
    }
    [pscustomobject]@{
        Windows = [string]$os.Caption
        Build = [int]$os.BuildNumber
        Architecture = [string]$architecture
        FreeBytes = [long]$drive.AvailableFreeSpace
        MemoryBytes = [long]$os.TotalVisibleMemorySize * 1KB
        Gpu = ($gpus -join ', ')
        NvidiaMemoryMB = $nvidiaMemory
        NvidiaDriver = $nvidiaDriver
    }
}

# Returns the reasons that block installation. An empty result means the PC qualifies.
function Test-PCFixerAiSystem {
    param([Parameter(Mandatory)]$Info, [long]$RequiredFreeBytes = 12GB)

    if ($Info.Build -lt 17763) { 'Windows 10 sürüm 1809 veya daha yenisi gerekir.' }
    if ($Info.Architecture -ne 'AMD64') { 'Yapay zekâ tanısı 64 bit Intel/AMD işlemcili Windows gerektirir.' }
    if ($Info.MemoryBytes -lt 7GB) { 'En az 8 GB sistem belleği gerekir.' }
    if ($Info.FreeBytes -lt $RequiredFreeBytes) {
        'Kurulum için en az {0:N0} GB boş disk alanı gerekir. Şu an {1:N1} GB boş.' -f ($RequiredFreeBytes / 1GB), ($Info.FreeBytes / 1GB)
    }
}

function Get-PCFixerAiDevice {
    param([Parameter(Mandatory)]$Info)
    # CUDA 12.6 wheels need a 561+ driver; the model needs about 4 GB of video memory.
    if ($Info.NvidiaMemoryMB -ge 3800 -and $Info.NvidiaDriver -ge 561) { return 'cuda' }
    'cpu'
}

function Test-PCFixerAiModelLink {
    param([string]$Link)
    $uri = $null
    if (-not [uri]::TryCreate($Link, [UriKind]::Absolute, [ref]$uri)) { return $false }
    $uri.Scheme -eq 'https' -and $uri.Host -match '(\A|\.)(bilge|tubitak)\.gov\.tr\z'
}

# Windows PowerShell's HttpWebRequest follows a redirect from https to http. A download that
# started over https must also end there, since PCFixer runs code from the packages it fetches.
function Assert-PCFixerAiSecureRedirect {
    param([Parameter(Mandatory)][uri]$Requested, [Parameter(Mandatory)][uri]$Final, [string]$Label = 'Dosya')
    if ($Requested.Scheme -eq 'https' -and $Final.Scheme -ne 'https') {
        throw ('{0} güvenli olmayan bir bağlantıya yönlendirildi. İndirme durduruldu.' -f $Label)
    }
}

# Resumable download. A partial file is kept at "<Destination>.part" until it is complete.
function Save-PCFixerAiDownload {
    param([Parameter(Mandatory)][string]$Uri, [Parameter(Mandatory)][string]$Destination, [string]$Label = 'Dosya')

    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $part = $Destination + '.part'
    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Destination))
    $offset = 0L
    if ([IO.File]::Exists($part)) { $offset = [IO.FileInfo]::new($part).Length }

    $response = $null
    $request = [Net.HttpWebRequest][Net.WebRequest]::Create($Uri)
    $request.UserAgent = 'PCFixer'
    $request.Timeout = 30000
    $request.ReadWriteTimeout = 60000
    if ($offset -gt 0) { $request.AddRange([long]$offset) }
    try { $response = [Net.HttpWebResponse]$request.GetResponse() }
    catch [Net.WebException] {
        $failed = $_.Exception.Response
        if ($failed -and [int]$failed.StatusCode -eq 416) {
            # The partial file does not fit this resource. Start again.
            $failed.Close()
            [IO.File]::Delete($part)
            return Save-PCFixerAiDownload -Uri $Uri -Destination $Destination -Label $Label
        }
        if ($failed) { $failed.Close() }
        throw ('{0} indirilemedi. İnternet bağlantısını kontrol edip yeniden deneyin. Ayrıntı: {1}' -f $Label, $_.Exception.Message)
    }

    $input = $output = $null
    try {
        Assert-PCFixerAiSecureRedirect -Requested $request.RequestUri -Final $response.ResponseUri -Label $Label
        if ($response.ResponseUri.AbsolutePath -match 'baglanti-gecersiz|invalid-link') {
            throw 'İndirme bağlantısının süresi dolmuş veya bağlantı geçersiz.'
        }
        if ($response.ContentType -match '\Atext/html') {
            throw ('{0} yerine bir web sayfası döndü. Bağlantı geçersiz olabilir.' -f $Label)
        }
        $resumed = $offset -gt 0 -and [int]$response.StatusCode -eq 206
        if ($resumed -and [string]$response.Headers['Content-Range'] -notmatch ('\Abytes {0}-' -f $offset)) {
            throw 'Sunucu indirmeyi beklenen konumdan sürdürmedi.'
        }
        if (-not $resumed) { $offset = 0L }
        $length = [long]$response.ContentLength
        $total = if ($length -ge 0) { $offset + $length } else { -1L }
        if ($resumed) { Write-Host ('{0} indirmesi {1:N0} MB noktasından sürdürülüyor.' -f $Label, ($offset / 1MB)) }

        $input = $response.GetResponseStream()
        $mode = if ($resumed) { [IO.FileMode]::Append } else { [IO.FileMode]::Create }
        $output = [IO.File]::Open($part, $mode, [IO.FileAccess]::Write, [IO.FileShare]::None)
        $buffer = [byte[]]::new(1MB)
        $received = $offset
        $clock = [Diagnostics.Stopwatch]::StartNew()
        try {
            while (($read = $input.Read($buffer, 0, $buffer.Length)) -gt 0) {
                $output.Write($buffer, 0, $read)
                $received += $read
                if ($clock.ElapsedMilliseconds -ge 500) {
                    $clock.Restart()
                    if ($total -gt 0) {
                        Write-Progress -Activity "$Label indiriliyor" -Status ('{0:N0} / {1:N0} MB' -f ($received / 1MB), ($total / 1MB)) -PercentComplete ([int][Math]::Min(100, 100 * $received / $total))
                    }
                    else { Write-Progress -Activity "$Label indiriliyor" -Status ('{0:N0} MB' -f ($received / 1MB)) }
                }
            }
        }
        catch [IO.IOException], [Net.WebException] {
            throw ('{0} indirmesi yarıda kaldı. Yeniden denediğinizde kaldığı yerden sürer. Ayrıntı: {1}' -f $Label, $_.Exception.Message)
        }
        if ($total -gt 0 -and $received -lt $total) {
            throw ('{0} indirmesi yarıda kaldı. Yeniden denediğinizde kaldığı yerden sürer.' -f $Label)
        }
    }
    finally {
        if ($output) { $output.Dispose() }
        if ($input) { $input.Dispose() }
        $response.Close()
        Write-Progress -Activity "$Label indiriliyor" -Completed
    }
    if ([IO.File]::Exists($Destination)) { [IO.File]::Delete($Destination) }
    [IO.File]::Move($part, $Destination)
    $Destination
}

# Finds the model directory inside an extracted package and describes its format.
function Get-PCFixerAiModelInfo {
    param([Parameter(Mandatory)][string]$Path)

    if (-not [IO.Directory]::Exists($Path)) { throw 'Model klasörü bulunamadı.' }
    $configs = @(Get-ChildItem -LiteralPath $Path -Filter 'config.json' -File -Recurse -Depth 3 | Sort-Object { $_.FullName.Length })
    $directory = if ($configs.Count) { $configs[0].DirectoryName } else { $null }
    if (-not $directory) {
        if (@(Get-ChildItem -LiteralPath $Path -Filter '*.gguf' -File -Recurse -Depth 3).Count) {
            throw 'Paket GGUF biçiminde. Bu sürüm Transformers (safetensors) paketini destekler.'
        }
        throw 'Pakette config.json bulunamadı. Bilge-embedding-1B model paketini seçtiğinizden emin olun.'
    }
    $files = @(Get-ChildItem -LiteralPath $directory -File)
    $format = if (@($files | Where-Object Name -like '*.safetensors').Count) { 'safetensors' }
        elseif (@($files | Where-Object Name -like 'pytorch_model*.bin').Count) { 'pytorch' }
        else { throw 'Pakette model ağırlığı (safetensors) bulunamadı.' }
    if (-not @($files | Where-Object { $_.Name -in @('tokenizer.json','tokenizer.model','vocab.json','vocab.txt') }).Count) {
        throw 'Pakette metni işlemek için gereken tokenizer dosyası bulunamadı.'
    }
    $index = Join-Path $directory 'model.safetensors.index.json'
    if ([IO.File]::Exists($index)) {
        $map = (Get-Content -LiteralPath $index -Raw -Encoding UTF8 | ConvertFrom-Json).weight_map
        foreach ($shard in @($map.PSObject.Properties | ForEach-Object { [string]$_.Value } | Sort-Object -Unique)) {
            if (-not [IO.File]::Exists((Join-Path $directory $shard))) { throw "Model paketi eksik. Bulunamayan ağırlık dosyası: $shard" }
        }
    }
    $config = Get-Content -LiteralPath (Join-Path $directory 'config.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $version = $null
    if ($config.PSObject.Properties['transformers_version'] -and [string]$config.transformers_version -match '\A(\d+\.\d+)(\.\d+)?') {
        $version = if ($Matches[2]) { $Matches[1] + $Matches[2] } else { $Matches[1] + '.0' }
    }
    $modules = [IO.File]::Exists((Join-Path $directory 'modules.json'))
    $einops = @($files | Where-Object Extension -eq '.py' | Where-Object {
        [IO.File]::ReadAllText($_.FullName) -match '(?m)^\s*(from|import)\s+einops\b'
    }).Count -gt 0
    [pscustomobject]@{
        Directory = $directory
        Format = $format
        TransformersVersion = $version
        SentenceTransformers = $modules
        SentencePiece = [bool]@($files | Where-Object Name -eq 'tokenizer.model').Count
        Einops = $einops
    }
}

# Cheap identity of an installed model: file names and sizes.
function Get-PCFixerAiModelFingerprint {
    param([Parameter(Mandatory)][string]$Directory)
    $list = @(Get-ChildItem -LiteralPath $Directory -File -Recurse | Where-Object FullName -notmatch '__pycache__' |
        Sort-Object FullName | ForEach-Object { '{0}:{1}' -f $_.Name, $_.Length }) -join '|'
    $sha = [Security.Cryptography.SHA256]::Create()
    try { [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($list))).Replace('-', '') }
    finally { $sha.Dispose() }
}

# The Windows Downloads folder, plus download folders that browsers are often pointed at on other drives.
function Get-PCFixerAiDownloadFolders {
    $known = $null
    try {
        $key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders'
        $known = [Environment]::ExpandEnvironmentVariables([string](Get-ItemProperty -LiteralPath $key -ErrorAction Stop).'{374DE290-123F-4565-9164-39C4925E467B}')
    }
    catch { }
    if (-not $known) { $known = Join-Path ([Environment]::GetFolderPath('UserProfile')) 'Downloads' }
    $known
    foreach ($drive in [IO.DriveInfo]::GetDrives()) {
        if ($drive.DriveType -ne 'Fixed' -or -not $drive.IsReady) { continue }
        foreach ($name in 'Downloads', 'İndirilenler', 'indirilenler') { Join-Path $drive.RootDirectory.FullName $name }
    }
}

function Find-PCFixerAiModelPackage {
    param([string[]]$Directories = @(Get-PCFixerAiDownloadFolders))
    foreach ($directory in $Directories) {
        if (-not [IO.Directory]::Exists($directory)) { continue }
        Get-ChildItem -LiteralPath $directory | Where-Object {
            $_.Name -match '(?i)bilge.*embedding' -and ($_.PSIsContainer -or $_.Name -match '(?i)\.(zip|tar|tar\.gz|tgz)\z')
        } | Sort-Object LastWriteTime -Descending | ForEach-Object { $_.FullName }
    }
}

# A local package contains code that the model loader runs, so the user confirms it first.
function Confirm-PCFixerAiLocalPackage {
    param([Parameter(Mandatory)][string]$Source)

    Write-Host ('Kurulacak model paketi | {0}' -f $Source) -ForegroundColor Cyan
    Write-Host 'Paketteki kod bu bilgisayarda çalışır. Yalnız TÜBİTAK sitesinden indirdiğiniz dosyayı onaylayın.'
    $hash = $null
    if ([IO.File]::Exists($Source)) {
        $hash = (Get-FileHash -LiteralPath $Source -Algorithm SHA256).Hash
        Write-Host ('Paket SHA-256 | {0}' -f $hash)
    }
    $answer = ([string](Read-Host 'Onaylamak için E | veya indirme sayfasındaki SHA-256 değerini yapıştırın | Vazgeçmek için Enter')).Trim()
    if ($answer -ieq 'E') { return }
    if ($hash -and $answer -ieq $hash) { Write-Host 'SHA-256 eşleşti.' -ForegroundColor Green; return }
    if ($answer -match '\A[0-9A-Fa-f]{64}\z') { throw 'SHA-256 eşleşmedi. Dosyayı resmi siteden yeniden indirin.' }
    throw 'Model paketi onaylanmadığı için kurulmadı.'
}

# Extracts or copies a package into the PCFixer model directory. The old model stays until the new one is valid.
function Install-PCFixerAiModelPackage {
    param([Parameter(Mandatory)][string]$Source, [string]$Root = (Get-PCFixerAiRoot))

    $target = Join-Path $Root 'model'
    $staging = Join-Path $Root ('model-staging-' + [guid]::NewGuid().ToString('N'))
    $null = [IO.Directory]::CreateDirectory($staging)
    try {
        if ([IO.Directory]::Exists($Source)) {
            Write-Host 'Model dosyaları kopyalanıyor.'
            Get-ChildItem -LiteralPath $Source | Copy-Item -Destination $staging -Recurse -Force
        }
        elseif ([IO.File]::Exists($Source)) {
            $tar = Join-Path ([Environment]::SystemDirectory) 'tar.exe'
            if (-not [IO.File]::Exists($tar)) { throw 'Paketi açmak için Windows tar.exe bulunamadı.' }
            Write-Host 'Model paketi açılıyor. Bu işlem birkaç dakika sürebilir.'
            $previous = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            try { & $tar -xf $Source -C $staging 2>&1 | Out-Null }
            finally { $ErrorActionPreference = $previous }
            if ($LASTEXITCODE -ne 0) { throw 'Model paketi açılamadı. Dosya eksik veya bozuk olabilir, yeniden indirin.' }
        }
        else { throw 'Model dosyası bulunamadı.' }

        $info = Get-PCFixerAiModelInfo -Path $staging
        $relative = $info.Directory.Substring([IO.Path]::GetFullPath($staging).TrimEnd('\').Length).TrimStart('\')
        if ([IO.Directory]::Exists($target)) { Remove-Item -LiteralPath $target -Recurse -Force }
        [IO.Directory]::Move($staging, $target)
        $directory = if ($relative) { Join-Path $target $relative } else { $target }
        Get-PCFixerAiModelInfo -Path $directory
    }
    finally {
        if ([IO.Directory]::Exists($staging)) { Remove-Item -LiteralPath $staging -Recurse -Force }
    }
}

# Obtains the official package: Downloads folder, official link, then guided browser download.
function Get-PCFixerAiModelSource {
    param([string]$Root = (Get-PCFixerAiRoot))

    $found = @(Find-PCFixerAiModelPackage)
    if ($found.Count) {
        Write-Host ('İndirilenler klasöründe model paketi bulundu | {0}' -f $found[0]) -ForegroundColor Cyan
        return $found[0]
    }
    $archive = Join-Path $Root 'downloads\Bilge-embedding-1B.package'
    if ([IO.File]::Exists($archive)) { return $archive }

    $linkFile = Join-Path $Root 'downloads\link.txt'
    $link = $script:PCFixerAiModelLink
    if ([IO.File]::Exists($linkFile)) { $link = [IO.File]::ReadAllText($linkFile).Trim() }
    $opened = $false
    while ($true) {
        if ($link) {
            try {
                $saved = Save-PCFixerAiDownload -Uri $link -Destination $archive -Label 'Bilge-embedding-1B'
                Remove-Item -LiteralPath $linkFile -Force -ErrorAction SilentlyContinue
                return $saved
            }
            catch {
                Write-Host $_.Exception.Message -ForegroundColor Yellow
                # Remember only a link that started delivering the file, so the next start can resume it.
                if ([IO.File]::Exists("$archive.part")) { [IO.File]::WriteAllText($linkFile, $link) }
                else { Remove-Item -LiteralPath $linkFile -Force -ErrorAction SilentlyContinue }
            }
        }
        Write-Host ''
        Write-Host 'Model, TÜBİTAK sitesindeki indirme formuyla veriliyor. Hesap veya şifre gerekmez.' -ForegroundColor Cyan
        Write-Host ('1. {0} sayfasında Bilge-embedding-1B için "Modeli İndir" düğmesine basın.' -f $script:PCFixerAiModelPage)
        Write-Host '2. Formu doldurun, koşulları inceleyip onaylayın ve e-postanıza gelen kodu girin.'
        Write-Host '3. "Doğrudan indirme" bağlantısıyla dosyayı İndirilenler klasörüne indirin.'
        if (-not $opened) {
            try { Start-Process $script:PCFixerAiModelPage; $opened = $true }
            catch { Write-Host $script:PCFixerAiModelPage }
        }
        $answer = ([string](Read-Host 'İndirme bitince Enter | veya dosya yolu / doğrudan indirme bağlantısı | Vazgeçmek için 0')).Trim().Trim('"')
        if ($answer -eq '0') { throw 'Model indirilmediği için yapay zekâ kurulumu tamamlanmadı.' }
        $link = $null
        if (-not $answer) {
            $found = @(Find-PCFixerAiModelPackage)
            if ($found.Count) { return $found[0] }
            Write-Host 'İndirilenler klasöründe adı "bilge" ve "embedding" içeren paket bulunamadı. Dosya yolunu yapıştırabilirsiniz.' -ForegroundColor Yellow
        }
        elseif ($answer -match '\Ahttps?://') {
            if (Test-PCFixerAiModelLink $answer) { $link = $answer }
            else { Write-Host 'Yalnız bilge.gov.tr veya tubitak.gov.tr üzerindeki https bağlantıları kabul edilir.' -ForegroundColor Yellow }
        }
        elseif (Test-Path -LiteralPath $answer) { return (Resolve-Path -LiteralPath $answer).ProviderPath }
        else { Write-Host 'Bu yolda dosya bulunamadı.' -ForegroundColor Yellow }
    }
}

function Get-PCFixerAiRequirements {
    param([Parameter(Mandatory)]$Model)

    $transformers = $script:PCFixerAiDefaultTransformers
    if ($Model.TransformersVersion -and [version]$Model.TransformersVersion -gt [version]'4.51.0') { $transformers = $Model.TransformersVersion }
    $list = @(
        [pscustomobject]@{ Name = 'torch'; Minimum = '2.5.0'; Below = '3.0.0'; Install = "torch==$($script:PCFixerAiTorchVersion)" }
        [pscustomobject]@{ Name = 'transformers'; Minimum = $transformers; Below = ('{0}.0.0' -f (([version]$transformers).Major + 1)); Install = "transformers==$transformers" }
        [pscustomobject]@{ Name = 'safetensors'; Minimum = '0.4.0'; Below = '1.0.0'; Install = 'safetensors<1' }
    )
    if ($Model.SentencePiece) { $list += [pscustomobject]@{ Name = 'sentencepiece'; Minimum = '0.1.99'; Below = '1.0.0'; Install = 'sentencepiece<1' } }
    if ($Model.SentenceTransformers) { $list += [pscustomobject]@{ Name = 'sentence-transformers'; Minimum = '5.0.0'; Below = '7.0.0'; Install = 'sentence-transformers>=5,<6' } }
    if ($Model.Einops) { $list += [pscustomobject]@{ Name = 'einops'; Minimum = '0.7.0'; Below = '1.0.0'; Install = 'einops<1' } }
    $list
}

# Installed versions of the requested packages for one interpreter. Returns $null if it cannot run.
function Get-PCFixerAiPackageVersions {
    param([Parameter(Mandatory)][string]$Python, [Parameter(Mandatory)][string[]]$Names)

    if (-not [IO.File]::Exists($Python)) { return }
    # Single quotes only: Windows PowerShell 5.1 does not preserve double quotes in native arguments.
    $code = "import sys,importlib.metadata as m`nprint('python=%d.%d' % sys.version_info[:2])`nfor n in sys.argv[1:]:`n    try: print(n+'='+m.version(n))`n    except Exception: print(n+'=')"
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { $lines = @(& $Python -I -c $code @Names 2>$null) }
    catch { return }
    finally { $ErrorActionPreference = $previous }
    if ($LASTEXITCODE -ne 0) { return }
    $versions = @{}
    foreach ($line in $lines) {
        $pair = ([string]$line).Split([char[]]'=', 2)
        if ($pair.Count -eq 2) { $versions[$pair[0]] = $pair[1] }
    }
    $versions
}

# Requirements that are absent or outside the accepted version range.
function Get-PCFixerAiMissingPackages {
    param([Parameter(Mandatory)]$Requirements, [AllowNull()]$Versions, [string]$Device = 'cpu')

    foreach ($requirement in $Requirements) {
        $text = if ($Versions) { [string]$Versions[$requirement.Name] } else { '' }
        $compatible = $false
        if ($text -match '\A(\d+\.\d+(\.\d+)?)') {
            $found = [version]$Matches[1]
            $compatible = $found -ge [version]$requirement.Minimum -and $found -lt [version]$requirement.Below
        }
        # A CPU-only torch build cannot use a supported NVIDIA card.
        if ($compatible -and $requirement.Name -eq 'torch' -and $Device -eq 'cuda' -and $text -notmatch '\+cu') { $compatible = $false }
        if (-not $compatible) { $requirement }
    }
}

function Invoke-PCFixerAiPython {
    param([Parameter(Mandatory)][string]$Python, [Parameter(Mandatory)][string[]]$Arguments, [Parameter(Mandatory)][string]$Failure)
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $config = $env:PIP_CONFIG_FILE
    $env:PIP_CONFIG_FILE = 'nul'
    try { & $Python @Arguments | Out-Host }
    finally { $ErrorActionPreference = $previous; $env:PIP_CONFIG_FILE = $config }
    if ($LASTEXITCODE -ne 0) { throw $Failure }
}

# Embeddable CPython from python.org, private to PCFixer. No administrator rights, no PATH changes.
function Install-PCFixerAiPython {
    param([string]$Root = (Get-PCFixerAiRoot))

    $runtime = Join-Path $Root 'runtime'
    $python = Join-Path $runtime 'python.exe'
    $versions = Get-PCFixerAiPackageVersions -Python $python -Names 'pip'
    if (-not $versions -or $versions['python'] -ne '3.12') {
        $version = $script:PCFixerAiPythonVersion
        $zip = Join-Path $Root "downloads\python-$version-embed-amd64.zip"
        if (-not [IO.File]::Exists($zip)) {
            $null = Save-PCFixerAiDownload -Uri "https://www.python.org/ftp/python/$version/python-$version-embed-amd64.zip" -Destination $zip -Label 'Python'
        }
        if ([IO.Directory]::Exists($runtime)) { Remove-Item -LiteralPath $runtime -Recurse -Force }
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        try { [IO.Compression.ZipFile]::ExtractToDirectory($zip, $runtime) }
        catch { [IO.File]::Delete($zip); throw 'Python paketi açılamadı. Yeniden deneyin.' }
        $signature = Get-AuthenticodeSignature -LiteralPath $python
        if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch 'Python Software Foundation') {
            Remove-Item -LiteralPath $runtime -Recurse -Force
            [IO.File]::Delete($zip)
            throw 'İndirilen Python dosyasının dijital imzası doğrulanamadı.'
        }
        $pth = @(Get-ChildItem -LiteralPath $runtime -Filter 'python*._pth')[0].FullName
        $content = [IO.File]::ReadAllText($pth).Replace('#import site', 'import site')
        [IO.File]::WriteAllText($pth, $content)
        $versions = Get-PCFixerAiPackageVersions -Python $python -Names 'pip'
        if (-not $versions) { throw 'Kurulan Python çalıştırılamadı.' }
    }
    if (-not $versions['pip']) {
        $getPip = Join-Path $Root 'downloads\get-pip.py'
        if ([IO.File]::Exists($getPip)) { [IO.File]::Delete($getPip) }
        $null = Save-PCFixerAiDownload -Uri 'https://bootstrap.pypa.io/get-pip.py' -Destination $getPip -Label 'pip'
        Invoke-PCFixerAiPython -Python $python -Arguments @('-I', $getPip, '--no-warn-script-location') -Failure 'Python paket yöneticisi kurulamadı.'
    }
    $python
}

# Reuses a compatible interpreter; otherwise installs only what the private runtime is missing.
function Install-PCFixerAiRuntime {
    param([Parameter(Mandatory)]$Model, [string]$Device = 'cpu', [string]$Root = (Get-PCFixerAiRoot), [switch]$PrivateOnly)

    $requirements = @(Get-PCFixerAiRequirements -Model $Model)
    $names = [string[]]@($requirements | ForEach-Object Name)
    $private = Join-Path $Root 'runtime\python.exe'
    $candidates = @($private)
    if (-not $PrivateOnly) {
        $candidates += @(Get-Command -Name 'python.exe' -CommandType Application -ErrorAction SilentlyContinue |
            ForEach-Object Source | Where-Object { $_ -notmatch '\\WindowsApps\\' })
    }
    foreach ($candidate in $candidates) {
        $versions = Get-PCFixerAiPackageVersions -Python $candidate -Names $names
        if ($versions -and -not @(Get-PCFixerAiMissingPackages -Requirements $requirements -Versions $versions -Device $Device).Count) {
            Write-Host ('Uyumlu çalışma zamanı zaten kurulu | {0}' -f $candidate)
            return $candidate
        }
    }

    $python = Install-PCFixerAiPython -Root $Root
    $versions = Get-PCFixerAiPackageVersions -Python $python -Names $names
    $missing = @(Get-PCFixerAiMissingPackages -Requirements $requirements -Versions $versions -Device $Device)
    $common = @('-I', '-m', 'pip', 'install', '--disable-pip-version-check', '--no-warn-script-location', '--only-binary=:all:', '--retries', '5')
    $torch = @($missing | Where-Object Name -eq 'torch')
    if ($torch.Count) {
        $index = if ($Device -eq 'cuda') { 'https://download.pytorch.org/whl/cu126' } else { 'https://download.pytorch.org/whl/cpu' }
        Write-Host ('PyTorch kuruluyor ({0}). İndirme boyutu büyük olabilir.' -f $Device.ToUpperInvariant()) -ForegroundColor Cyan
        $force = if ($versions -and $versions['torch']) { @('--force-reinstall') } else { @() }
        # PyPI stays available for torch's own dependencies.
        Invoke-PCFixerAiPython -Python $python -Arguments ($common + $force + @($torch[0].Install, '--index-url', $index, '--extra-index-url', 'https://pypi.org/simple')) -Failure 'PyTorch kurulamadı. İnternet bağlantısını ve boş disk alanını kontrol edin.'
    }
    $others = @($missing | Where-Object Name -ne 'torch' | ForEach-Object Install)
    if ($others.Count) {
        Write-Host ('Model kitaplıkları kuruluyor | {0}' -f ($others -join ', ')) -ForegroundColor Cyan
        Invoke-PCFixerAiPython -Python $python -Arguments ($common + $others + @('--index-url', 'https://pypi.org/simple')) -Failure 'Model kitaplıkları kurulamadı. İnternet bağlantısını kontrol edin.'
    }
    $versions = Get-PCFixerAiPackageVersions -Python $python -Names $names
    $left = @(Get-PCFixerAiMissingPackages -Requirements $requirements -Versions $versions -Device $Device)
    if ($left.Count) { throw ('Kurulum sonrasında eksik bileşen kaldı: {0}' -f (($left | ForEach-Object Name) -join ', ')) }
    $python
}

# Starts the offline worker. It loads the model once and keeps it until Stop-PCFixerAiWorker,
# so loading can run while the user types and every later request reuses the loaded model.
function Start-PCFixerAiWorker {
    param([Parameter(Mandatory)]$State, [string]$Worker = $script:PCFixerAiWorker)

    $work = Join-Path ([IO.Path]::GetTempPath()) ('PCFixer-AI-' + [guid]::NewGuid().ToString('N'))
    $null = [IO.Directory]::CreateDirectory($work)
    $log = Join-Path $work 'worker.log'
    $start = [Diagnostics.ProcessStartInfo]::new([string]$State.Python)
    $start.Arguments = '-I -X utf8 "{0}" --model "{1}" --device {2} --log "{3}"' -f $Worker, $State.ModelDirectory, $State.Device, $log
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    # The worker moves its error output to the log once it starts. This keeps what Python reports before that.
    $start.RedirectStandardError = $true
    $start.StandardErrorEncoding = [Text.UTF8Encoding]::new($false)
    try { $process = [Diagnostics.Process]::Start($start) }
    catch {
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
        throw ('Yerel model çalıştırılamadı. Ayrıntı: {0}' -f $_.Exception.Message)
    }
    [pscustomobject]@{ Process = $process; Directory = $work; Log = $log; Errors = $process.StandardError.ReadToEndAsync(); Ready = $false; Stopped = $false }
}

function Stop-PCFixerAiWorker {
    param([AllowNull()]$Worker)

    if ($null -eq $Worker -or $Worker.Stopped) { return }
    $Worker.Stopped = $true
    try {
        if (-not $Worker.Process.HasExited) {
            # Closing the input ends the worker's request loop.
            try { $Worker.Process.StandardInput.Close() } catch { }
            if (-not $Worker.Process.WaitForExit(5000)) {
                try { $Worker.Process.Kill() } catch { }
                $null = $Worker.Process.WaitForExit(5000)
            }
        }
    }
    finally {
        $Worker.Process.Dispose()
        Remove-Item -LiteralPath $Worker.Directory -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# The worker's last log or error line explains a failure that happened before it could reply.
function New-PCFixerAiWorkerFailure {
    param([Parameter(Mandatory)]$Worker, [string]$Detail)

    if (-not $Detail) {
        $null = $Worker.Process.WaitForExit(5000)
        $text = ''
        try {
            $stream = [IO.File]::Open($Worker.Log, 'Open', 'Read', 'ReadWrite, Delete')
            try { $text = [IO.StreamReader]::new($stream, [Text.Encoding]::UTF8).ReadToEnd() }
            finally { $stream.Dispose() }
        }
        catch { }
        if (-not $text.Trim() -and $Worker.Errors.Wait(5000)) { $text = $Worker.Errors.Result }
        $Detail = [string](@($text -split '\r?\n' | Where-Object { $_.Trim() }) | Select-Object -Last 1)
    }
    if ($Detail -match 'MemoryError|out of memory|not enough memory') { return 'Model için yeterli bellek yok. Açık uygulamaları kapatıp yeniden deneyin.' }
    'Yerel model çalıştırılamadı. Ayrıntı: {0}' -f $Detail
}

function Read-PCFixerAiWorkerReply {
    param([Parameter(Mandatory)]$Worker, [int]$TimeoutMilliseconds = 900000)

    $pending = $Worker.Process.StandardOutput.ReadLineAsync()
    if (-not $pending.Wait($TimeoutMilliseconds)) {
        Stop-PCFixerAiWorker $Worker
        throw 'Model 15 dakika içinde yanıt vermedi.'
    }
    $line = $pending.Result
    if ($null -eq $line) {
        $message = New-PCFixerAiWorkerFailure -Worker $Worker
        Stop-PCFixerAiWorker $Worker
        throw $message
    }
    $reply = ConvertFrom-Json -InputObject $line
    if ($reply.PSObject.Properties['error']) { throw (New-PCFixerAiWorkerFailure -Worker $Worker -Detail ([string]$reply.error)) }
    $reply
}

# Sends one request to a running worker and returns one vector per text.
function Invoke-PCFixerAiWorker {
    param([Parameter(Mandatory)]$Worker, [Parameter(Mandatory)][string[]]$Texts)

    if ($Worker.Stopped) { throw 'Yerel model kapatıldı.' }
    # The first reply arrives when the model has finished loading.
    if (-not $Worker.Ready) {
        $null = Read-PCFixerAiWorkerReply -Worker $Worker
        $Worker.Ready = $true
    }
    # Written as UTF-8 bytes: Windows PowerShell cannot set the encoding of a child's standard input.
    $json = ConvertTo-Json -InputObject @{ texts = [string[]]$Texts } -Depth 3 -Compress
    $bytes = [Text.Encoding]::UTF8.GetBytes($json + "`n")
    try {
        $pipe = $Worker.Process.StandardInput.BaseStream
        $pipe.Write($bytes, 0, $bytes.Length)
        $pipe.Flush()
    }
    catch [IO.IOException] {
        $message = New-PCFixerAiWorkerFailure -Worker $Worker
        Stop-PCFixerAiWorker $Worker
        throw $message
    }
    $reply = Read-PCFixerAiWorkerReply -Worker $Worker
    if (@($reply.vectors).Count -ne $Texts.Count) { throw 'Model beklenen sayıda sonuç döndürmedi.' }
    foreach ($vector in $reply.vectors) { , ([double[]]$vector) }
}

# The saved state counts as ready only if the verified model and interpreter are still unchanged.
function Get-PCFixerAiState {
    param([string]$Root = (Get-PCFixerAiRoot))

    $path = Join-Path $Root 'state.json'
    if (-not [IO.File]::Exists($path)) { return }
    try {
        $state = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
        if (-not [IO.File]::Exists($state.Python) -or -not [IO.Directory]::Exists($state.ModelDirectory)) { return }
        if ((Get-PCFixerAiModelFingerprint -Directory $state.ModelDirectory) -ne $state.Fingerprint) { return }
        $state
    }
    catch { return }
}

# Loads the model offline and checks that a sample complaint reaches the expected module.
function Test-PCFixerAiOffline {
    param([Parameter(Mandatory)][scriptblock]$Embedder)

    $sample = 'Oyun oynarken görüntü ikide bir donup takılıyor'
    $match = Resolve-PCFixerAiSymptom -Complaint $sample -Embedder $Embedder
    [pscustomobject]@{
        Passed = (-not $match.Ambiguous -and $match.Module -eq 'GameStutter')
        Sample = $sample
        Match = $match
    }
}

# With -Session, the worker that passed the check is left running in $Session.Worker for the caller.
function Install-PCFixerAi {
    param([string]$Root = (Get-PCFixerAiRoot), [hashtable]$Session)

    Write-Host 'Yapay zekâ ilk kurulumu' -ForegroundColor Cyan
    $system = Get-PCFixerAiSystemInfo -Root $Root
    $device = Get-PCFixerAiDevice -Info $system
    Write-Host ('{0} (derleme {1}) | {2}' -f $system.Windows, $system.Build, $system.Architecture)
    Write-Host ('Boş disk {0:N1} GB | Bellek {1:N1} GB | Ekran kartı {2}' -f ($system.FreeBytes / 1GB), ($system.MemoryBytes / 1GB), $system.Gpu)
    Write-Host ('Çalıştırma aygıtı | {0}' -f $(if ($device -eq 'cuda') { 'NVIDIA ekran kartı' } else { 'İşlemci' }))

    $null = [IO.Directory]::CreateDirectory($Root)
    $model = $null
    $modelPath = Join-Path $Root 'model'
    if ([IO.Directory]::Exists($modelPath)) {
        try { $model = Get-PCFixerAiModelInfo -Path $modelPath; Write-Host 'Model zaten kurulu.' }
        catch { Write-Host 'Kurulu model eksik, yeniden alınacak.' -ForegroundColor Yellow }
    }
    $required = if ($model) { 8GB } else { 15GB }
    if ([IO.File]::Exists((Join-Path $Root 'runtime\Lib\site-packages\torch\__init__.py'))) { $required = if ($model) { 1GB } else { 10GB } }
    $problems = @(Test-PCFixerAiSystem -Info $system -RequiredFreeBytes $required)
    if ($problems.Count) { throw ($problems -join ' ') }

    if (-not $model) {
        $source = Get-PCFixerAiModelSource -Root $Root
        # The archive PCFixer fetched itself came from the official HTTPS host.
        if ($source -ne (Join-Path $Root 'downloads\Bilge-embedding-1B.package')) { Confirm-PCFixerAiLocalPackage -Source $source }
        try { $model = Install-PCFixerAiModelPackage -Source $source -Root $Root }
        catch {
            # A broken archive that PCFixer downloaded must not be reused on the next attempt.
            if ($source -eq (Join-Path $Root 'downloads\Bilge-embedding-1B.package')) { Remove-Item -LiteralPath $source -Force -ErrorAction SilentlyContinue }
            throw
        }
        $downloaded = Join-Path $Root 'downloads\Bilge-embedding-1B.package'
        if ([IO.File]::Exists($downloaded)) { [IO.File]::Delete($downloaded) }
    }

    $python = Install-PCFixerAiRuntime -Model $model -Device $device -Root $Root
    $state = [pscustomobject]@{
        Python = $python
        ModelDirectory = $model.Directory
        Device = $device
        Fingerprint = Get-PCFixerAiModelFingerprint -Directory $model.Directory
        VerifiedUtc = $null
    }
    Write-Host 'Model ağ kullanmadan yüklenip örnek bir şikâyetle sınanıyor.' -ForegroundColor Cyan
    $aiWorker = Start-PCFixerAiWorker -State $state
    if ($Session) { $Session.Worker = $aiWorker }
    try {
        $check = Test-PCFixerAiOffline -Embedder { param($Texts) Invoke-PCFixerAiWorker -Worker $aiWorker -Texts $Texts }
    }
    finally { if (-not $Session) { Stop-PCFixerAiWorker $aiWorker } }
    if (-not $check.Passed) {
        throw 'Model yüklendi ancak örnek şikâyet doğru tanı modülüyle eşleşmedi. Yapay zekâ etkinleştirilmedi.'
    }
    $state.VerifiedUtc = [datetime]::UtcNow.ToString('o')
    [IO.File]::WriteAllText((Join-Path $Root 'state.json'), (ConvertTo-Json -InputObject $state), [Text.Encoding]::UTF8)
    Write-Host 'Yapay Zekâ Hazır' -ForegroundColor Green
    $state
}
