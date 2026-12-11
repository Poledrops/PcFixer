Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

. (Join-Path (Split-Path -Parent $PSScriptRoot) 'Modules\Maintenance.ps1')

# DISM yüzde çubuğunu "\r[=== N% ===] " biçiminde, satır sonu olmadan yeniler. Son güncelleme
# (%100) araç uzun bir bitiş işi yaparken bile ekrana hemen yansımalıdır; yoksa ekranda eski
# yüzde (örn. %97,9) takılı kalmış gibi görünür.
$script:log = [Collections.Generic.List[object]]::new()
$script:watch = [Diagnostics.Stopwatch]::StartNew()
function Write-Host { $script:log.Add([pscustomobject]@{ Seconds = $script:watch.Elapsed.TotalSeconds; Text = ($args -join ' ') }) }

$scriptPath = Join-Path ([IO.Path]::GetTempPath()) ('pcfixer-progress-' + [guid]::NewGuid().ToString('N') + '.ps1')
try {
    [IO.File]::WriteAllText($scriptPath, @'
$o = [Console]::Out
foreach ($p in '10.0','97.9','100.0') { $o.Write("`r[=== $p% ===] "); $o.Flush(); Start-Sleep -Milliseconds 200 }
Start-Sleep -Seconds 6
$o.Write("`r`nThe operation completed successfully.`r`n")
'@)
    $script:watch.Restart()
    $null = Invoke-PCFixerNative -Tool 'WindowsPowerShell\v1.0\powershell.exe' -Arguments ('-NoProfile -File "{0}"' -f $scriptPath) -Stage 'Sahte DISM'
}
finally { Remove-Item -LiteralPath $scriptPath -Force -ErrorAction SilentlyContinue }

$full = @($script:log | Where-Object { $_.Text -match '100\.0%' })
$done = @($script:log | Where-Object { $_.Text -match 'completed successfully' })
if ($full.Count -ne 1 -or $done.Count -ne 1) { throw 'Beklenen ilerleme ve sonuç satırları alınamadı.' }
if ($done[0].Seconds - $full[0].Seconds -lt 3) { throw 'Son %100.0 güncellemesi araç bitene kadar ekrana yansımadı.' }

# sfc.exe yönlendirildiğinde UTF-16LE yazar. Türkçe sonuç iletisi bozulmadan okunmalı ve tanınmalıdır.
$turkishSfc = 'Windows Kaynak Koruması herhangi bir bütünlük ihlali bulmadı.'
$scriptPath = Join-Path ([IO.Path]::GetTempPath()) ('pcfixer-utf16-' + [guid]::NewGuid().ToString('N') + '.ps1')
try {
    [IO.File]::WriteAllText($scriptPath, @"
`$bytes = [Text.Encoding]::Unicode.GetBytes('$turkishSfc' + "``r``n")
`$out = [Console]::OpenStandardOutput()
`$out.Write(`$bytes, 0, `$bytes.Length)
`$out.Flush()
"@, [Text.UTF8Encoding]::new($true))
    $script:log.Clear()
    $null = Invoke-PCFixerNative -Tool 'WindowsPowerShell\v1.0\powershell.exe' -Arguments ('-NoProfile -File "{0}"' -f $scriptPath) -Stage 'Sahte SFC' -StreamEncoding ([Text.Encoding]::Unicode)
}
finally { Remove-Item -LiteralPath $scriptPath -Force -ErrorAction SilentlyContinue }
if (@($script:log | Where-Object { $_.Text -ceq $turkishSfc }).Count -ne 1) { throw 'UTF-16 SFC çıktısı bozulmadan okunamadı.' }
if ((Get-PCFixerNativeCheckResult sfc.exe '/verifyonly' 'SFC' 0 $turkishSfc).State -ne 'Clear') { throw 'Türkçe SFC sonucu tanınmadı.' }

Remove-Item Function:\Write-Host
Write-Host 'Native progress tests passed (carriage-return progress lines are not held back, UTF-16 tool output is decoded).'
