#requires -Version 5.1
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

$project = Split-Path -Parent $PSScriptRoot
. (Join-Path $project 'Modules\AiSetup.ps1')
. (Join-Path $project 'Modules\AiDiagnosis.ps1')

function Assert-Ai {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

# Stand-in for the model: each module is one axis. These tests check PCFixer's logic, not Bilge's accuracy.
$axes = @{}
$position = 0
foreach ($entry in (Get-PCFixerAiModules).GetEnumerator()) {
    foreach ($example in $entry.Value.Examples) { $axes[$example] = $position }
    $position++
}
$embedder = {
    param($Texts)
    foreach ($text in $Texts) {
        $vector = [double[]]@(0, 0, 0, 0, 0)
        if ($axes.ContainsKey($text)) { $vector[$axes[$text]] = 1 }
        else {
            if ($text -match 'oyun') { $vector[0] = 1 }
            if ($text -match 'kapan') { $vector[1] = 1 }
            if ($text -match 'yavaş aç') { $vector[2] = 1 }
            if ($text -match 'disk') { $vector[3] = 1 }
            if (-not ($vector | Measure-Object -Sum).Sum) { $vector[4] = 1 }
        }
        , $vector
    }
}

$fixture = Join-Path ([IO.Path]::GetTempPath()) ('PCFixer-AiTests-' + [guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($fixture)
$server = $null
$listener = $null
try {
    # Supported systems: Windows 10 and 11 builds pass, old builds, ARM and a full disk do not.
    foreach ($build in 17763, 19045, 22631, 26100) {
        $info = [pscustomobject]@{ Build = $build; Architecture = 'AMD64'; MemoryBytes = 16GB; FreeBytes = 100GB; NvidiaMemoryMB = 0; NvidiaDriver = 0.0 }
        Assert-Ai (-not @(Test-PCFixerAiSystem -Info $info).Count) "Build $build must be accepted."
    }
    $bad = [pscustomobject]@{ Build = 17134; Architecture = 'ARM64'; MemoryBytes = 4GB; FreeBytes = 1GB; NvidiaMemoryMB = 0; NvidiaDriver = 0.0 }
    Assert-Ai (@(Test-PCFixerAiSystem -Info $bad).Count -eq 4) 'Every unmet requirement must be reported.'
    Assert-Ai ((Get-PCFixerAiDevice -Info $bad) -eq 'cpu') 'A system without a suitable GPU uses the CPU.'

    # Only official HTTPS links are accepted for the model.
    Assert-Ai (Test-PCFixerAiModelLink 'https://www.bilge.gov.tr/api/indir/abc?dil=tr') 'The official link must be accepted.'
    foreach ($link in 'http://www.bilge.gov.tr/a', 'https://bilge.gov.tr.example.com/a', 'https://huggingface.co/BILGEM-AI', 'https://evilbilge.gov.tr.co/a') {
        Assert-Ai (-not (Test-PCFixerAiModelLink $link)) "The link must be rejected: $link"
    }

    # Compatible components are not reinstalled.
    $plain = [pscustomobject]@{ TransformersVersion = '4.57.1'; SentencePiece = $false; SentenceTransformers = $false; Einops = $false }
    $requirements = @(Get-PCFixerAiRequirements -Model $plain)
    $installed = @{ torch = '2.7.1+cpu'; transformers = '4.57.3'; safetensors = '0.8.0' }
    Assert-Ai (-not @(Get-PCFixerAiMissingPackages -Requirements $requirements -Versions $installed).Count) 'Compatible packages must be kept.'
    $missing = @(Get-PCFixerAiMissingPackages -Requirements $requirements -Versions $installed -Device cuda)
    Assert-Ai ($missing.Count -eq 1 -and $missing[0].Name -eq 'torch') 'A CPU torch build must be replaced when the GPU is used.'
    $installed.transformers = '4.40.0'
    Assert-Ai (@(Get-PCFixerAiMissingPackages -Requirements $requirements -Versions $installed).Name -eq 'transformers') 'An old package must be updated.'

    # Interrupted download: the first response breaks half way, the second one resumes with Range.
    $payload = [byte[]]::new(3MB)
    [Random]::new(7).NextBytes($payload)
    $probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    $probe.Start(); $port = $probe.LocalEndpoint.Port; $probe.Stop()
    $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, $port)
    $listener.Start()
    $log = [Collections.ArrayList]::Synchronized([Collections.ArrayList]::new())
    $server = [PowerShell]::Create()
    $null = $server.AddScript({
        param($listener, $payload, $log)
        for ($turn = 0; $turn -lt 4; $turn++) {
            $client = $listener.AcceptTcpClient()
            $stream = $client.GetStream()
            $reader = [IO.StreamReader]::new($stream)
            $request = @(while ($line = $reader.ReadLine()) { $line }) -join "`n"
            $null = $log.Add($request)
            $start = 0
            if ($request -match 'Range: bytes=(\d+)-') { $start = [int]$Matches[1] }
            if ($request -match 'GET /expired') {
                $head = "HTTP/1.1 302 Found`r`nLocation: /baglanti-gecersiz/`r`nContent-Length: 0`r`nConnection: close`r`n`r`n"
                $count = 0
            }
            elseif ($request -match 'GET /baglanti-gecersiz') {
                $head = "HTTP/1.1 200 OK`r`nContent-Type: text/html`r`nContent-Length: 0`r`nConnection: close`r`n`r`n"
                $count = 0
            }
            else {
                $left = $payload.Length - $start
                $status = if ($start) { "206 Partial Content`r`nContent-Range: bytes $start-$($payload.Length - 1)/$($payload.Length)" } else { '200 OK' }
                $head = "HTTP/1.1 $status`r`nContent-Type: application/zip`r`nContent-Length: $left`r`nConnection: close`r`n`r`n"
                $count = if ($turn -eq 0) { 1MB } else { $left }
            }
            $bytes = [Text.Encoding]::ASCII.GetBytes($head)
            $stream.Write($bytes, 0, $bytes.Length)
            if ($count) { $stream.Write($payload, $start, $count) }
            $stream.Flush()
            $client.Close()
        }
    }).AddArgument($listener).AddArgument($payload).AddArgument($log)
    $async = $server.BeginInvoke()

    $target = Join-Path $fixture 'model.zip'
    $failed = $false
    try { $null = Save-PCFixerAiDownload -Uri "http://127.0.0.1:$port/model" -Destination $target }
    catch { $failed = $_.Exception.Message -match 'yarıda' }
    Assert-Ai ($failed -and [IO.File]::Exists("$target.part") -and -not [IO.File]::Exists($target)) 'A broken download must keep only the partial file.'
    $null = Save-PCFixerAiDownload -Uri "http://127.0.0.1:$port/model" -Destination $target
    Assert-Ai ($log[1] -match 'Range: bytes=[1-9]\d*-') 'The second attempt must ask for the remaining bytes.'
    Assert-Ai ([Convert]::ToBase64String([IO.File]::ReadAllBytes($target)) -ceq [Convert]::ToBase64String($payload)) 'The resumed file must match the source.'
    $message = ''
    try { $null = Save-PCFixerAiDownload -Uri "http://127.0.0.1:$port/expired" -Destination (Join-Path $fixture 'other.zip') }
    catch { $message = $_.Exception.Message }
    Assert-Ai ($message -match 'geçersiz') 'An expired link must be explained instead of saved as a model.'

    # A download that starts over https must not be finished over http.
    $downgraded = $false
    try { Assert-PCFixerAiSecureRedirect -Requested 'https://www.bilge.gov.tr/api/indir/x' -Final 'http://cdn.example/x.zip' }
    catch { $downgraded = $_.Exception.Message -match 'güvenli olmayan' }
    Assert-Ai $downgraded 'A redirect from https to http must stop the download.'
    Assert-PCFixerAiSecureRedirect -Requested 'https://www.bilge.gov.tr/api/indir/x' -Final 'https://cdn.example/x.zip'
    Assert-PCFixerAiSecureRedirect -Requested 'http://127.0.0.1/model' -Final 'http://127.0.0.1/model'

    # A local package is installed only after the user confirms it or its hash matches.
    $local = Join-Path $fixture 'local.zip'
    [IO.File]::WriteAllText($local, 'package')
    $hash = (Get-FileHash -LiteralPath $local -Algorithm SHA256).Hash
    foreach ($case in @(@('E', $true), @($hash, $true), @('', $false), @(('0' * 64), $false))) {
        $script:reply = $case[0]
        function Read-Host { param($Prompt) $script:reply }
        $accepted = $true
        try { Confirm-PCFixerAiLocalPackage -Source $local }
        catch { $accepted = $false }
        Assert-Ai ($accepted -eq $case[1]) "Unexpected package confirmation result for '$($case[0])'."
    }
    Remove-Item Function:\Read-Host

    # Package inspection.
    $package = Join-Path $fixture 'package\Bilge-embedding-1B'
    $null = [IO.Directory]::CreateDirectory($package)
    [IO.File]::WriteAllText((Join-Path $package 'config.json'), '{"transformers_version":"4.57.1"}')
    [IO.File]::WriteAllText((Join-Path $package 'tokenizer.json'), '{}')
    [IO.File]::WriteAllText((Join-Path $package 'model-00001-of-00002.safetensors'), 'x')
    [IO.File]::WriteAllText((Join-Path $package 'model.safetensors.index.json'), '{"weight_map":{"a":"model-00001-of-00002.safetensors","b":"model-00002-of-00002.safetensors"}}')
    $incomplete = $false
    try { $null = Get-PCFixerAiModelInfo -Path $package }
    catch { $incomplete = $_.Exception.Message -match '00002-of-00002' }
    Assert-Ai $incomplete 'A missing weight shard must be rejected.'
    [IO.File]::WriteAllText((Join-Path $package 'model-00002-of-00002.safetensors'), 'x')
    $root = Join-Path $fixture 'ai'
    $model = Install-PCFixerAiModelPackage -Source (Join-Path $fixture 'package') -Root $root
    Assert-Ai ($model.Format -eq 'safetensors' -and $model.TransformersVersion -eq '4.57.1' -and $model.Directory.StartsWith((Join-Path $root 'model'))) 'A complete package must be installed.'

    # Offline reopen: a verified state is reused without any download; a changed model is not trusted.
    $state = @{ Python = (Join-Path $PSHOME 'powershell.exe'); ModelDirectory = $model.Directory; Device = 'cpu'
        Fingerprint = (Get-PCFixerAiModelFingerprint -Directory $model.Directory); VerifiedUtc = '2026-12-11T00:00:00Z' }
    [IO.File]::WriteAllText((Join-Path $root 'state.json'), (ConvertTo-Json $state), [Text.Encoding]::UTF8)
    Assert-Ai ($null -ne (Get-PCFixerAiState -Root $root)) 'A finished setup must be reused on the next start.'
    [IO.File]::AppendAllText((Join-Path $model.Directory 'tokenizer.json'), ' ')
    Assert-Ai ($null -eq (Get-PCFixerAiState -Root $root)) 'A changed model must be verified again.'

    # The readiness gate needs the sample complaint to reach the game module.
    Assert-Ai (Test-PCFixerAiOffline -Embedder $embedder).Passed 'A correct match must pass the gate.'
    $blind = { param($Texts) foreach ($text in $Texts) { , [double[]]@(1, 1) } }
    Assert-Ai (-not (Test-PCFixerAiOffline -Embedder $blind).Passed) 'A model that cannot separate complaints must not pass.'

    # A clear complaint needs no question; an unclear one gets exactly one.
    $script:questions = 0
    $never = { param($Question) $script:questions++; '' }
    Assert-Ai ((Select-PCFixerAiModule -Complaint 'disk doldu' -Embedder $embedder -Ask $never) -eq 'DiskSpace' -and $script:questions -eq 0) 'A clear complaint must match directly.'
    $result = Select-PCFixerAiModule -Complaint 'bir tuhaflık var' -Embedder $embedder -Ask $never
    Assert-Ai ($null -eq $result -and $script:questions -eq 1) 'An unanswered unclear complaint must stay undetermined.'
    $script:questions = 0
    $result = Select-PCFixerAiModule -Complaint 'bir tuhaflık var' -Embedder $embedder -Ask { param($Question) $script:questions++; 'oyun içinde oluyor' }
    Assert-Ai ($result -eq 'GameStutter' -and $script:questions -eq 1) 'A clarification must resolve the complaint.'
    $script:questions = 0
    $result = Select-PCFixerAiModule -Complaint 'bir tuhaflık var' -Embedder $embedder -Ask { param($Question) $script:questions++; 'bilmiyorum' }
    Assert-Ai ($null -eq $result -and $script:questions -eq 1) 'Only one clarifying question may be asked.'

    # History comparison across two disk diagnoses.
    $memoryPath = Join-Path $fixture 'diagnoses.json'
    $script:free = 40GB
    $measure = { param($Module) [pscustomobject]@{ Symptom = $Module; Disk = [pscustomobject]@{ Drive = 'C'; FreeBytes = $script:free; TotalBytes = 200GB; LargestFolders = @() } } }
    $maintenance = @([pscustomobject]@{ Date = '2026-12-01T10:00:00Z'; Warnings = 1; Criticals = 0; Volumes = @([pscustomobject]@{ Drive = 'C'; FreePercent = 30 }) })
    $first = Invoke-PCFixerAiCase -Complaint 'disk doluyor' -Embedder $embedder -Ask $never -Measure $measure -MemoryPath $memoryPath -Maintenance $maintenance
    Assert-Ai ($first.Changes[0] -match 'daha önce' -and $first.Evidence.Conclusion -match '\ABelirsiz' -and $first.Similar.Count -eq 1) 'The first diagnosis has no earlier record and enough space is not a cause.'
    $script:free = 5GB
    $second = Invoke-PCFixerAiCase -Complaint 'disk yine doldu' -Embedder $embedder -Ask $never -Measure $measure -MemoryPath $memoryPath -Maintenance $maintenance
    Assert-Ai (($second.Changes -join ' ') -match '40 -> 5' -and $second.Evidence.Conclusion -notmatch '\ABelirsiz') 'The change since the previous diagnosis must be shown.'
    Assert-Ai (@($second.Similar | Where-Object Source -eq 'Tanı').Count -eq 1 -and @(Read-PCFixerAiMemory -Path $memoryPath).Count -eq 2) 'Earlier diagnoses must be found and kept.'

    # The model is released before the measurement, which may be a game under load.
    $script:order = @()
    $null = Invoke-PCFixerAiCase -Complaint 'disk doldu' -Embedder $embedder -Ask $never -MemoryPath (Join-Path $fixture 'order.json') `
        -Measure { param($Module) $script:order += 'measure' } -EmbedderDone { $script:order += 'released' }
    Assert-Ai (($script:order -join ',') -ceq 'released,measure') 'The embedding model must be released before measuring.'

    # Worker protocol: a stand-in process loads once, keeps serving UTF-8 requests and reports failures.
    $stub = Join-Path $fixture 'worker.exe'
    Add-Type -OutputAssembly $stub -OutputType ConsoleApplication -ReferencedAssemblies System.Web.Extensions -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Text;
using System.Web.Script.Serialization;
public static class StubWorker
{
    public static int Main(string[] args)
    {
        string log = null, model = null;
        for (int i = 0; i < args.Length - 1; i++)
        {
            if (args[i] == "--log") log = args[i + 1];
            if (args[i] == "--model") model = args[i + 1];
        }
        if (model.EndsWith("broken"))
        {
            Console.Error.WriteLine("MemoryError: cannot allocate");
            return 1;
        }
        File.WriteAllText(log, "loaded\n");
        var output = new StreamWriter(Console.OpenStandardOutput(), new UTF8Encoding(false));
        output.NewLine = "\n";
        output.AutoFlush = true;
        output.WriteLine("{\"ready\": true}");
        var input = new StreamReader(Console.OpenStandardInput(), new UTF8Encoding(false));
        var json = new JavaScriptSerializer();
        int requests = 0;
        string line;
        while ((line = input.ReadLine()) != null)
        {
            requests++;
            var texts = (object[])((Dictionary<string, object>)json.DeserializeObject(line))["texts"];
            if ((string)texts[0] == "fail")
            {
                output.WriteLine("{\"error\": \"ValueError: rejected\"}");
                continue;
            }
            var vectors = new List<double[]>();
            foreach (string text in texts) vectors.Add(new double[] { text.Length, text.Split('ş').Length - 1, requests });
            output.WriteLine(json.Serialize(new Dictionary<string, object> { { "vectors", vectors } }));
        }
        return 0;
    }
}
'@
    $stubState = [pscustomobject]@{ Python = $stub; ModelDirectory = (Join-Path $fixture 'model'); Device = 'cpu' }
    # Smart App Control or an application control policy may refuse a freshly built program.
    # That says nothing about PCFixer, so only these checks are skipped.
    $worker = $null
    try { $worker = Start-PCFixerAiWorker -State $stubState }
    catch { Write-Host ('Model işlemi testleri atlandı: deneme programı başlatılamadı. {0}' -f $_.Exception.Message) -ForegroundColor Yellow }
    if ($worker) {
        try {
            $workerFirst = @(Invoke-PCFixerAiWorker -Worker $worker -Texts @('şikâyet ış', 'oyun'))
            $workerFailure = ''
            try { $null = Invoke-PCFixerAiWorker -Worker $worker -Texts @('fail') } catch { $workerFailure = $_.Exception.Message }
            $workerSecond = @(Invoke-PCFixerAiWorker -Worker $worker -Texts @("satır`nyeni"))
            Assert-Ai ($workerFirst.Count -eq 2 -and $workerFirst[0][0] -eq 10 -and $workerFirst[0][1] -eq 2) 'Turkish text must reach the model unchanged.'
            Assert-Ai ($workerFailure -match 'ValueError' -and $workerSecond[0][0] -eq 10 -and $workerSecond[0][2] -eq 3) 'One loaded model must keep serving after a failed request.'
            $workerProcess = $worker.Process.Id
            $workerDirectory = $worker.Directory
        }
        finally { Stop-PCFixerAiWorker $worker }
        Assert-Ai ($worker.Stopped -and -not (Get-Process -Id $workerProcess -ErrorAction SilentlyContinue) -and -not [IO.Directory]::Exists($workerDirectory)) 'A stopped worker must leave no process or files.'
        Stop-PCFixerAiWorker $worker

        $broken = Start-PCFixerAiWorker -State ([pscustomobject]@{ Python = $stub; ModelDirectory = 'broken'; Device = 'cpu' })
        $workerFailure = ''
        try { $null = Invoke-PCFixerAiWorker -Worker $broken -Texts @('x') } catch { $workerFailure = $_.Exception.Message }
        finally { Stop-PCFixerAiWorker $broken }
        Assert-Ai ($workerFailure -match 'yeterli bellek') 'An early worker failure must be explained.'
    }

    # Insufficient evidence stays undetermined.
    Assert-Ai ((Get-PCFixerAiEvidence -Module GameStutter -Report $null).Conclusion -match '\ABelirsiz') 'No measurement means no conclusion.'
    $shutdown = [pscustomobject]@{ Timeline = [pscustomobject]@{ Availability = 'Available'; Events = @([pscustomobject]@{ Signal = 'KernelPower41' }) }; NextStep = 'x' }
    $evidence = Get-PCFixerAiEvidence -Module UnexpectedShutdown -Report $shutdown
    Assert-Ai ($evidence.Metrics['KapanmaOlayı'] -eq 1 -and $evidence.Conclusion -match '\ABelirsiz') 'A shutdown event alone is not a cause.'
    $startup = [pscustomobject]@{ Boot = [pscustomobject]@{ State = 'RequiresAdministrator'; Recent = @() }
        Startup = [pscustomobject]@{ StartupInventoryAvailable = $true; StartupEntryCount = 12 }
        SlowComponents = [pscustomobject]@{ Items = @() }; NextStep = 'x' }
    $evidence = Get-PCFixerAiEvidence -Module Startup -Report $startup
    Assert-Ai ($evidence.Conclusion -match '\ABelirsiz' -and $evidence.NextCheck -match 'yönetici') 'Unreadable boot logs must lead to the next check.'

    # Chat stays on this computer.
    $refused = $false
    try { $null = Invoke-PCFixerAiLocalJson -Uri 'https://example.com/api/chat' }
    catch { $refused = $_.Exception.Message -match 'yalnız' }
    Assert-Ai $refused 'The chat client must refuse remote hosts.'

    # Follow-up chat: only a local text model is picked, and it receives the measurements.
    $script:sent = $null
    function Invoke-PCFixerAiLocalJson {
        param($Uri, $Body, $TimeoutSeconds)
        if ($Uri -match 'tags') {
            return [pscustomobject]@{ models = @([pscustomobject]@{ name = 'nomic-embed-text' }, [pscustomobject]@{ name = 'big:cloud' }, [pscustomobject]@{ name = 'local-chat:1b' }) }
        }
        $script:sent = $Body
        [pscustomobject]@{ message = [pscustomobject]@{ content = 'Yanıt' } }
    }
    Assert-Ai ((Get-PCFixerAiChatModel) -eq 'local-chat:1b') 'Embedding and cloud models must not be used for chat.'
    $script:inputs = [Collections.Generic.Queue[string]]::new([string[]]@('Ne yapmalıyım?', ''))
    function Read-Host { param($Prompt) $script:inputs.Dequeue() }
    Start-PCFixerAiChat -Complaint 'disk doldu' -Evidence $second.Evidence -Changes $second.Changes -Similar $second.Similar
    Assert-Ai ($script:sent.model -eq 'local-chat:1b' -and $script:sent.messages[0].content -match '5 GB' -and $script:sent.messages[1].content -eq 'Ne yapmalıyım?') 'The follow-up must be grounded in the measurements.'

    Write-Host 'AI tests passed.'
}
finally {
    if ($listener) { $listener.Stop() }
    if ($server) { $server.Dispose() }
    Remove-Item -LiteralPath $fixture -Recurse -Force -ErrorAction SilentlyContinue
}
