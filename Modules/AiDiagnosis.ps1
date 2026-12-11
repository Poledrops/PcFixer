# Turkish complaint matching, evidence summary, fault memory and optional local chat.
function Get-PCFixerAiModules {
    [ordered]@{
        GameStutter = [pscustomobject]@{
            Label = 'Oyun takılması'
            Examples = @(
                'Oyunda takılma ve kasma yaşıyorum'
                'Oyun oynarken ekran anlık donuyor'
                'FPS aniden düşüyor, oyun akıcı değil'
                'Oyunlar kasıyor ve görüntü atlıyor'
                'Maç sırasında saniyelik takılmalar oluyor'
                'Oyunun kare hızı dalgalanıyor'
            )
        }
        UnexpectedShutdown = [pscustomobject]@{
            Label = 'Beklenmedik kapanma'
            Examples = @(
                'Bilgisayar kendi kendine kapanıyor'
                'Durup dururken yeniden başlıyor'
                'Mavi ekran verip kapanıyor'
                'Çalışırken aniden elektrik gitmiş gibi sönüyor'
                'Bilgisayar habersizce reset atıyor'
                'Kullanırken birden kapanıp tekrar açılıyor'
            )
        }
        Startup = [pscustomobject]@{
            Label = 'Yavaş açılış'
            Examples = @(
                'Bilgisayar çok yavaş açılıyor'
                'Windows açılışı çok uzun sürüyor'
                'Güç düğmesine bastıktan sonra masaüstünün gelmesi dakikalar alıyor'
                'Açılışta uzun süre bekliyorum'
                'Başlangıçta bir sürü program açılıyor ve sistem geç hazır oluyor'
                'Oturum açtıktan sonra bilgisayar uzun süre kullanılamıyor'
            )
        }
        DiskSpace = [pscustomobject]@{
            Label = 'Disk doluluğu'
            Examples = @(
                'Diskim doldu, yer kalmadı'
                'C sürücüsü sürekli doluyor'
                'Depolama alanı yetersiz uyarısı alıyorum'
                'Boş alan kendi kendine azalıyor'
                'Yeni dosya kaydedemiyorum çünkü disk dolu'
                'Hangi klasörler bu kadar yer kaplıyor'
            )
        }
    }
}

function Get-PCFixerAiSimilarity {
    param([double[]]$First, [double[]]$Second)
    if ($First.Length -ne $Second.Length -or -not $First.Length) { throw 'Vektör boyutları uyuşmuyor.' }
    $dot = 0.0; $a = 0.0; $b = 0.0
    for ($index = 0; $index -lt $First.Length; $index++) {
        $dot += $First[$index] * $Second[$index]
        $a += $First[$index] * $First[$index]
        $b += $Second[$index] * $Second[$index]
    }
    if ($a -eq 0 -or $b -eq 0) { return 0.0 }
    $dot / [Math]::Sqrt($a * $b)
}

# Embeds the complaint with every module example. A small lead or a weak best score means "ask".
# The limits were set with Bilge-embedding-1B: unrelated complaints rarely lead by 0.05 or more.
function Resolve-PCFixerAiSymptom {
    param(
        [Parameter(Mandatory)][string]$Complaint,
        [Parameter(Mandatory)][scriptblock]$Embedder,
        [double]$MinimumScore = 0.45,
        [double]$MinimumLead = 0.05
    )

    $modules = Get-PCFixerAiModules
    $texts = [Collections.Generic.List[string]]::new()
    $texts.Add($Complaint)
    foreach ($entry in $modules.GetEnumerator()) { foreach ($example in $entry.Value.Examples) { $texts.Add($example) } }
    $vectors = @(& $Embedder $texts.ToArray())
    if ($vectors.Count -ne $texts.Count) { throw 'Model beklenen sayıda sonuç döndürmedi.' }

    $position = 1
    $scores = @(foreach ($entry in $modules.GetEnumerator()) {
        $similarities = @(foreach ($example in $entry.Value.Examples) {
            Get-PCFixerAiSimilarity $vectors[0] $vectors[$position]
            $position++
        })
        $best = @($similarities | Sort-Object -Descending | Select-Object -First 2)
        [pscustomobject]@{ Module = $entry.Key; Label = $entry.Value.Label; Score = ($best | Measure-Object -Average).Average }
    })
    $ranked = @($scores | Sort-Object Score -Descending)
    $lead = $ranked[0].Score - $ranked[1].Score
    [pscustomobject]@{
        Module = $ranked[0].Module
        Ambiguous = ($ranked[0].Score -lt $MinimumScore -or $lead -lt $MinimumLead)
        Candidates = @($ranked[0], $ranked[1])
        Scores = $ranked
    }
}

# Resolves a complaint with at most one clarifying question. Returns $null when it stays unclear.
function Select-PCFixerAiModule {
    param([Parameter(Mandatory)][string]$Complaint, [Parameter(Mandatory)][scriptblock]$Embedder, [Parameter(Mandatory)][scriptblock]$Ask)

    $match = Resolve-PCFixerAiSymptom -Complaint $Complaint -Embedder $Embedder
    if (-not $match.Ambiguous) { return $match.Module }
    $first = $match.Candidates[0]
    $second = $match.Candidates[1]
    $question = 'Tam anlayamadım. Sorun daha çok hangisi: 1) {0}  2) {1}? Numara yazın veya biraz daha anlatın' -f $first.Label, $second.Label
    $answer = ([string](& $Ask $question)).Trim()
    if ($answer -eq '1') { return $first.Module }
    if ($answer -eq '2') { return $second.Module }
    if (-not $answer) { return }
    $retry = Resolve-PCFixerAiSymptom -Complaint "$Complaint. $answer" -Embedder $Embedder
    if (-not $retry.Ambiguous) { return $retry.Module }
}

# Turns one measurement report into numbers, readable findings, a conclusion and the next check.
# The conclusion stays "Belirsiz" unless the measurement itself shows the problem.
function Get-PCFixerAiEvidence {
    param([Parameter(Mandatory)][string]$Module, [AllowNull()]$Report)

    $metrics = [ordered]@{}
    $findings = [Collections.Generic.List[string]]::new()
    $conclusion = 'Belirsiz. Ölçümler nedeni belirlemek için yeterli değil.'
    $next = ''
    if ($null -eq $Report) {
        $findings.Add('Ölçüm yapılmadı.')
        $next = 'Sorun yaşanırken ölçümü yeniden çalıştırın.'
    }
    else {
        switch ($Module) {
            'DiskSpace' {
                $disk = $Report.Disk
                $metrics['BoşAlanGB'] = [Math]::Round($disk.FreeBytes / 1GB, 2)
                $metrics['BoşAlanYüzde'] = [Math]::Round(100.0 * $disk.FreeBytes / $disk.TotalBytes, 1)
                $findings.Add(('{0}: sürücüsünde {1} GB (%{2}) boş alan var.' -f $disk.Drive, $metrics['BoşAlanGB'], $metrics['BoşAlanYüzde']))
                foreach ($folder in @($disk.LargestFolders | Select-Object -First 3)) {
                    $findings.Add(('Büyük klasör: {0} ({1:N1} GB)' -f $folder.Path, ($folder.Bytes / 1GB)))
                }
                if ($metrics['BoşAlanYüzde'] -lt 10 -or $metrics['BoşAlanGB'] -lt 10) {
                    $conclusion = 'Sürücü dolmak üzere: boş alan düşük ölçüldü.'
                    $next = 'Listelenen büyük klasörleri inceleyin ve gerekmeyen dosyaları kendiniz kaldırın.'
                }
                else {
                    $conclusion = 'Belirsiz. Boş alan şu an düşük değil.'
                    $next = 'Birkaç gün sonra aynı taramayı tekrarlayıp büyüyen klasörleri karşılaştırın.'
                }
            }
            'Startup' {
                $recent = @($Report.Boot.Recent)
                if ($recent.Count) {
                    $metrics['SonAçılışSaniye'] = [Math]::Round($recent[0].BootMilliseconds / 1000.0, 1)
                    $findings.Add(('Son ölçülen açılış {0} saniye.' -f $metrics['SonAçılışSaniye']))
                }
                else { $findings.Add('Açılış süresi okunamadı veya kayıt yok.') }
                if ($Report.Startup.StartupInventoryAvailable) {
                    $metrics['BaşlangıçKaydı'] = [int]$Report.Startup.StartupEntryCount
                    $findings.Add(('Başlangıçta {0} kayıt var.' -f $metrics['BaşlangıçKaydı']))
                }
                $slow = @($Report.SlowComponents.Items)
                foreach ($item in @($slow | Select-Object -First 3)) {
                    $findings.Add(('Windows gecikme kaydetti: {0} {1} ({2:N1} sn)' -f $item.Kind, $item.Name, ($item.MaximumDelayMilliseconds / 1000)))
                }
                if ($slow.Count) {
                    $conclusion = ('Windows açılışta gecikme kaydetmiş. En büyüğü: {0}. Tek neden olduğu kesin değil.' -f $slow[0].Name)
                    $next = 'Bu bileşeni güncelleyin veya başlangıçtan kapatıp açılış süresini yeniden ölçün.'
                }
                elseif ($Report.Boot.State -eq 'RequiresAdministrator') {
                    $next = 'Açılış günlüğü için ana menüden Sorunumu bul > Yavaş açılıyor ölçümünü yönetici oturumunda çalıştırın.'
                }
                else { $next = [string]$Report.NextStep }
            }
            'UnexpectedShutdown' {
                $events = @($Report.Timeline.Events)
                $metrics['KapanmaOlayı'] = @($events | Where-Object { $_.Signal -in @('KernelPower41','UnexpectedShutdown6008') }).Count
                $metrics['MaviEkran'] = @($events | Where-Object Signal -eq 'BugCheck1001').Count
                $metrics['DonanımUyarısı'] = @($events | Where-Object Signal -eq 'HardwareWhea').Count
                $metrics['DepolamaUyarısı'] = @($events | Where-Object { $_.Signal -in @('DiskIo','StorageTimeout','FileSystemNtfs') }).Count
                $findings.Add(('Beklenmedik kapanma kaydı {0}, mavi ekran {1}, donanım uyarısı {2}, depolama uyarısı {3}.' -f $metrics['KapanmaOlayı'], $metrics['MaviEkran'], $metrics['DonanımUyarısı'], $metrics['DepolamaUyarısı']))
                if ($Report.Timeline.Availability -ne 'Available') { $findings.Add('Olay günlüğü kapsamı eksik.') }
                $conclusion = 'Belirsiz. Olay kayıtları kapanmanın nedenini tek başına göstermez.'
                $next = [string]$Report.NextStep
            }
            'GameStutter' {
                $stutter = $Report.Stutter
                $metrics['OrtalamaFPS'] = [Math]::Round([double]$Report.Frame.AverageFps, 1)
                $metrics['EnUzunKareMs'] = [Math]::Round([double]$Report.Frame.LongestFrameTimeMs, 1)
                $metrics['TakılanKare'] = [int]$stutter.HitchCount
                $findings.Add(('Ortalama {0} FPS, en uzun kare {1} ms, eşiği geçen {2} kare.' -f $metrics['OrtalamaFPS'], $metrics['EnUzunKareMs'], $metrics['TakılanKare']))
                $related = @($stutter.Resources | Where-Object NextStep)
                foreach ($resource in $related) { $findings.Add(('{0}: {1}' -f $resource.Resource, $resource.State)) }
                $conclusion = if ($related.Count) { 'Belirsiz. Bazı kaynaklar takılmalarla birlikte yükselmiş, bu neden olduklarını kanıtlamaz.' }
                    elseif (-not $stutter.HitchCount) { 'Belirsiz. Bu kayıtta takılma ölçülmedi.' }
                    else { 'Belirsiz. Takılma ölçüldü ancak ilişkili bir kaynak görünmedi.' }
                $next = if ($related.Count) { [string]$related[0].NextStep } else { [string]$stutter.NextStep }
            }
        }
    }
    [pscustomobject]@{ Module = $Module; Metrics = $metrics; Findings = $findings.ToArray(); Conclusion = $conclusion; NextCheck = $next }
}

function Get-PCFixerAiMemoryPath {
    Join-Path (Get-PCFixerAiRoot) 'diagnoses.json'
}

function Read-PCFixerAiMemory {
    param([string]$Path = (Get-PCFixerAiMemoryPath))
    if (-not [IO.File]::Exists($Path)) { return }
    try { $data = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json }
    catch { return }
    foreach ($entry in $data) {
        if ($entry.PSObject.Properties['Module'] -and $entry.PSObject.Properties['Metrics'] -and $entry.PSObject.Properties['Summary']) { $entry }
    }
}

function Add-PCFixerAiMemory {
    param([Parameter(Mandatory)][string]$Complaint, [Parameter(Mandatory)]$Evidence, [string]$Path = (Get-PCFixerAiMemoryPath), [datetime]$Now = [datetime]::UtcNow)

    $record = [pscustomobject]@{
        Date = $Now.ToString('yyyy-MM-ddTHH:mm:ssZ')
        Module = $Evidence.Module
        Complaint = $Complaint
        Metrics = [pscustomobject]$Evidence.Metrics
        Summary = ('{0}. {1} {2}' -f (Get-PCFixerAiModules)[$Evidence.Module].Label, $Complaint, $Evidence.Conclusion)
    }
    $entries = @(@(Read-PCFixerAiMemory -Path $Path) + $record | Select-Object -Last 50)
    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($Path)))
    $temp = $Path + '.tmp'
    [IO.File]::WriteAllText($temp, (ConvertTo-Json -InputObject $entries -Depth 5), [Text.Encoding]::UTF8)
    if ([IO.File]::Exists($Path)) { [IO.File]::Replace($temp, $Path, [NullString]::Value) }
    else { [IO.File]::Move($temp, $Path) }
}

# Maintenance history snapshots described in Turkish so they can be searched like diagnosis records.
function ConvertTo-PCFixerAiMaintenanceText {
    param([Parameter(Mandatory)]$Entry)
    $volumes = @($Entry.Volumes | ForEach-Object { '{0} diskinde boş alan yüzde {1}' -f $_.Drive, $_.FreePercent }) -join ', '
    $low = if (@($Entry.Volumes | Where-Object { $_.FreePercent -lt 10 }).Count) { 'Disk dolu, yer azalmış. ' } else { '' }
    'Bakım raporu. {0}{1} uyarı, {2} kritik bulgu. {3}' -f $low, $Entry.Warnings, $Entry.Criticals, $volumes
}

function Format-PCFixerAiDate {
    param($Date)
    $parsed = [datetimeoffset]::MinValue
    if ($Date -is [datetime]) { return $Date.ToLocalTime().ToString('yyyy-MM-dd HH:mm') }
    if ([datetimeoffset]::TryParse([string]$Date, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$parsed)) {
        return $parsed.ToLocalTime().ToString('yyyy-MM-dd HH:mm')
    }
    [string]$Date
}

# Ranks earlier diagnosis records and maintenance reports by similarity to the complaint.
function Find-PCFixerAiSimilarReports {
    param([Parameter(Mandatory)][string]$Complaint, [object[]]$Memory = @(), [object[]]$Maintenance = @(),
        [Parameter(Mandatory)][scriptblock]$Embedder, [int]$Top = 3)

    $items = @(
        foreach ($entry in @($Memory | Where-Object { $_ } | Select-Object -Last 30)) {
            [pscustomobject]@{ Source = 'Tanı'; Date = $entry.Date; Text = [string]$entry.Summary }
        }
        foreach ($entry in @($Maintenance | Where-Object { $_ } | Select-Object -Last 10)) {
            [pscustomobject]@{ Source = 'Bakım'; Date = $entry.Date; Text = ConvertTo-PCFixerAiMaintenanceText $entry }
        }
    )
    if (-not $items.Count) { return }
    $vectors = @(& $Embedder ([string[]](@($Complaint) + @($items | ForEach-Object Text))))
    $ranked = for ($index = 0; $index -lt $items.Count; $index++) {
        $items[$index] | Add-Member -NotePropertyName Score -NotePropertyValue (Get-PCFixerAiSimilarity $vectors[0] $vectors[$index + 1]) -PassThru
    }
    $ranked | Sort-Object Score -Descending | Select-Object -First $Top
}

# What changed since the previous diagnosis of the same module.
function Compare-PCFixerAiEvidence {
    param([object[]]$Memory = @(), [Parameter(Mandatory)]$Evidence)

    $previous = @($Memory | Where-Object { $_ -and $_.Module -eq $Evidence.Module }) | Select-Object -Last 1
    if (-not $previous) { return 'Bu sorun için daha önce kaydedilmiş bir tanı yok. Sonraki tanıda karşılaştırılacak.' }
    $when = Format-PCFixerAiDate $previous.Date
    $compared = 0
    $changes = @(foreach ($name in @($Evidence.Metrics.Keys)) {
        $before = $previous.Metrics.PSObject.Properties[$name]
        if (-not $before -or $null -eq $before.Value) { continue }
        $compared++
        $difference = [Math]::Round([double]$Evidence.Metrics[$name] - [double]$before.Value, 2)
        if ($difference -ne 0) { '{0}: {1} -> {2} ({3:+0.##;-0.##}) | önceki tanı {4}' -f $name, $before.Value, $Evidence.Metrics[$name], $difference, $when }
    })
    if ($changes.Count) { return $changes }
    if ($compared) { return "$when tarihli tanıya göre ölçülen değerler değişmedi." }
    "$when tarihli tanıyla karşılaştırılabilecek ortak ölçüm yok."
}

# Optional chat uses a model already present in a local Ollama. Cloud-hosted entries are excluded.
function Get-PCFixerAiChatModel {
    param([string]$BaseUri = 'http://127.0.0.1:11434')
    try { $response = Invoke-PCFixerAiLocalJson -Uri "$BaseUri/api/tags" -TimeoutSeconds 3 }
    catch { return }
    @($response.models | Where-Object {
        $_.name -notmatch 'embed|cloud|bge|minilm' -and -not ($_.PSObject.Properties['remote_host'] -and $_.remote_host)
    } | ForEach-Object name) | Select-Object -First 1
}

function Invoke-PCFixerAiLocalJson {
    param([Parameter(Mandatory)][string]$Uri, $Body, [int]$TimeoutSeconds = 300)
    $request = [Net.HttpWebRequest][Net.WebRequest]::Create($Uri)
    if (-not $request.RequestUri.IsLoopback) { throw 'Sohbet yalnız bu bilgisayardaki modele bağlanır.' }
    $request.Proxy = $null
    $request.AllowAutoRedirect = $false
    $request.Timeout = $TimeoutSeconds * 1000
    $request.ReadWriteTimeout = $TimeoutSeconds * 1000
    if ($null -ne $Body) {
        $bytes = [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $Body -Depth 6))
        $request.Method = 'POST'
        $request.ContentType = 'application/json'
        $stream = $request.GetRequestStream()
        try { $stream.Write($bytes, 0, $bytes.Length) }
        finally { $stream.Dispose() }
    }
    $response = $request.GetResponse()
    try {
        $reader = [IO.StreamReader]::new($response.GetResponseStream(), [Text.Encoding]::UTF8)
        ConvertFrom-Json -InputObject $reader.ReadToEnd()
    }
    finally { $response.Close() }
}

function New-PCFixerAiChatMessages {
    param([Parameter(Mandatory)][string]$Complaint, [Parameter(Mandatory)]$Evidence, [string[]]$Changes = @(), [object[]]$Similar = @())
    $context = @(
        "Şikâyet: $Complaint"
        'Ölçümler:'
        $Evidence.Findings
        "Sonuç: $($Evidence.Conclusion)"
        "Sıradaki kontrol: $($Evidence.NextCheck)"
        'Geçmişe göre değişim:'
        $Changes
        'Benzer eski raporlar:'
        @($Similar | Where-Object { $_ } | ForEach-Object { '{0} {1}: {2}' -f $_.Source, (Format-PCFixerAiDate $_.Date), $_.Text })
    ) -join "`n"
    $rules = 'Sen PCFixer yardımcısısın. Yalnız aşağıdaki ölçüm ve raporlara dayanarak kısa ve Türkçe yanıt ver. Bu verilerde olmayan bir bilgiyi uydurma. Neden belirlenemiyorsa belirsiz olduğunu söyle. Dosya silmeyi veya ayar değiştirmeyi kendin yapamazsın.'
    @{ role = 'system'; content = "$rules`n`n$context" }
}

function Start-PCFixerAiChat {
    param([Parameter(Mandatory)][string]$Complaint, [Parameter(Mandatory)]$Evidence, [string[]]$Changes = @(), [object[]]$Similar = @())

    $model = Get-PCFixerAiChatModel
    if (-not $model) {
        Write-Host 'Takip soruları isteğe bağlıdır. Ollama çalışırken yerel bir sohbet modeli bulunursa burada soru sorabilirsiniz.' -ForegroundColor Gray
        return
    }
    $messages = [Collections.Generic.List[object]]::new()
    $messages.Add((New-PCFixerAiChatMessages -Complaint $Complaint -Evidence $Evidence -Changes $Changes -Similar $Similar))
    Write-Host "Takip sorusu sorabilirsiniz. Yerel sohbet modeli: $model" -ForegroundColor Cyan
    while ($true) {
        $question = ([string](Read-Host 'Soru | Bitirmek için Enter')).Trim()
        if (-not $question) { return }
        $messages.Add(@{ role = 'user'; content = $question })
        try {
            $reply = Invoke-PCFixerAiLocalJson -Uri 'http://127.0.0.1:11434/api/chat' -Body @{ model = $model; stream = $false; messages = $messages.ToArray(); options = @{ temperature = 0.2 } }
        }
        catch { Write-Host ('Sohbet modeli yanıt veremedi: {0}' -f $_.Exception.Message) -ForegroundColor Yellow; return }
        # Model output is untrusted text: strip terminal control characters.
        $answer = ([string]$reply.message.content) -replace '(?s)<think>.*?</think>', '' -replace '[\x00-\x08\x0B-\x1F\x7F-\x9F]', ''
        Write-Host $answer.Trim()
        $messages.Add(@{ role = 'assistant'; content = $answer })
    }
}

# Matches the complaint, runs the read-only measurement and reports evidence against history.
function Invoke-PCFixerAiCase {
    param(
        [Parameter(Mandatory)][string]$Complaint,
        [Parameter(Mandatory)][scriptblock]$Embedder,
        [Parameter(Mandatory)][scriptblock]$Ask,
        [Parameter(Mandatory)][scriptblock]$Measure,
        [string]$MemoryPath = (Get-PCFixerAiMemoryPath),
        [object[]]$Maintenance = @(),
        # Runs once the embedder is no longer needed, before the measurement.
        [scriptblock]$EmbedderDone
    )

    $module = Select-PCFixerAiModule -Complaint $Complaint -Embedder $Embedder -Ask $Ask
    if (-not $module) {
        Write-Host 'Sonuç belirsiz: şikâyet dört tanı alanından biriyle eşleştirilemedi. Sorunumu bul menüsünden elle seçebilirsiniz.' -ForegroundColor Yellow
        return
    }
    $label = (Get-PCFixerAiModules)[$module].Label
    Write-Host "Eşleşen tanı | $label" -ForegroundColor Cyan
    $memory = @(Read-PCFixerAiMemory -Path $MemoryPath)
    $similar = @(Find-PCFixerAiSimilarReports -Complaint $Complaint -Memory $memory -Maintenance $Maintenance -Embedder $Embedder)
    # A loaded model would take memory and processor time from the measurement, such as a game being measured.
    if ($EmbedderDone) { & $EmbedderDone }

    $report = & $Measure $module
    $evidence = Get-PCFixerAiEvidence -Module $module -Report $report
    $changes = @(Compare-PCFixerAiEvidence -Memory $memory -Evidence $evidence)

    Write-Host ''
    Write-Host 'Ölçülen bulgular' -ForegroundColor Cyan
    foreach ($finding in $evidence.Findings) { Write-Host "- $finding" }
    Write-Host 'Geçmişe göre değişim' -ForegroundColor Cyan
    foreach ($change in $changes) { Write-Host "- $change" }
    if ($similar.Count) {
        Write-Host 'Benzer eski raporlar' -ForegroundColor Cyan
        foreach ($item in $similar) { Write-Host ('- {0} | {1} | {2}' -f $item.Source, (Format-PCFixerAiDate $item.Date), $item.Text) }
    }
    Write-Host ('Sonuç | {0}' -f $evidence.Conclusion) -ForegroundColor White
    if ($evidence.NextCheck) { Write-Host ('Sıradaki kontrol | {0}' -f $evidence.NextCheck) }
    if ($null -ne $report) {
        try { Add-PCFixerAiMemory -Complaint $Complaint -Evidence $evidence -Path $MemoryPath }
        catch { Write-Host ('Tanı kaydedilemedi: {0}' -f $_.Exception.Message) -ForegroundColor Yellow }
    }
    [pscustomobject]@{ Module = $module; Evidence = $evidence; Changes = $changes; Similar = $similar }
}

# Menu entry. The AI runtime lives in a user-writable folder, so it never runs with administrator rights.
function Invoke-PCFixerAiDiagnosis {
    param([Parameter(Mandatory)]$Compatibility, [Parameter(Mandatory)][scriptblock]$Measure)

    if ($Compatibility.IsAdministrator) {
        $launcher = Join-Path (Split-Path -Parent $PSScriptRoot) 'pcfixer-ai.cmd'
        Write-Host 'Yapay zekâ tanısı güvenlik için yönetici yetkisi olmadan çalışır. Ayrı bir pencere açılıyor.' -ForegroundColor Cyan
        $explorer = Join-Path ([IO.Path]::GetDirectoryName([Environment]::SystemDirectory)) 'explorer.exe'
        Start-Process -FilePath $explorer -ArgumentList ('"{0}"' -f $launcher) -ErrorAction Stop
        Write-Host "Pencere açılmazsa $launcher dosyasına çift tıklayın."
        return
    }
    # One worker serves every embedding request of this diagnosis, so the model is loaded once.
    $aiSession = @{ Worker = $null }
    try {
        $state = Get-PCFixerAiState
        if ($state) { Write-Host 'Yapay Zekâ Hazır' -ForegroundColor Green }
        else { $state = Install-PCFixerAi -Session $aiSession }
        # Loading starts now and continues while the complaint is typed.
        if (-not $aiSession.Worker) { $aiSession.Worker = Start-PCFixerAiWorker -State $state }
        $embedder = { param($Texts) Invoke-PCFixerAiWorker -Worker $aiSession.Worker -Texts $Texts }

        $complaint = ([string](Read-Host 'Sorununuzu kendi cümlelerinizle yazın | Geri dönmek için Enter')).Trim()
        if (-not $complaint) { return }
        if ($complaint.Length -gt 500) { $complaint = $complaint.Substring(0, 500) }
        Write-Host 'Şikâyet yerel modelle inceleniyor. Model yüklenirken ilk yanıt bir dakikayı bulabilir.'
        $case = Invoke-PCFixerAiCase -Complaint $complaint -Embedder $embedder -Ask { param($Question) Read-Host $Question } `
            -Measure $Measure -Maintenance @(Read-PCFixerHistory) -EmbedderDone { Stop-PCFixerAiWorker $aiSession.Worker }
    }
    finally { Stop-PCFixerAiWorker $aiSession.Worker }
    if ($case) { Start-PCFixerAiChat -Complaint $complaint -Evidence $case.Evidence -Changes $case.Changes -Similar $case.Similar }
}
