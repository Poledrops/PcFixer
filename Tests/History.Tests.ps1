#requires -Version 5.1
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
. (Join-Path $PSScriptRoot '..\Modules\Assessment.ps1')
. (Join-Path $PSScriptRoot '..\Modules\PdfReport.ps1')
. (Join-Path $PSScriptRoot '..\Modules\History.ps1')

function Assert-HistoryTest {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

function New-Report {
    param([double]$FreePercent, [double]$Memory = 50)
    [pscustomobject]@{
        Cancelled = $false; Failed = $false; Results = @()
        Context = [pscustomobject]@{
            Profile = [pscustomobject]@{
                Disk = [pscustomobject]@{ Volumes = @([pscustomobject]@{ DriveLetter = 'C'; SizeBytes = 1000GB; FreeBytes = [long](10GB * $FreePercent) }) }
                Memory = [pscustomobject]@{ AvailablePercent = $Memory; CommittedPercent = 40 }
            }
        }
    }
}

$dir = Join-Path ([IO.Path]::GetTempPath()) ('pcfixer-history-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $dir
try {
    $path = Join-Path $dir 'sub\history.json'
    Assert-HistoryTest (@(Read-PCFixerHistory -Path $path).Count -eq 0) 'Missing history must read as empty.'

    $first = @(Save-PCFixerHistoryAndCompare -Report (New-Report 50) -Path $path)
    Assert-HistoryTest ($first.Count -eq 0) 'First run has nothing to compare.'
    Assert-HistoryTest (@(Read-PCFixerHistory -Path $path).Count -eq 1) 'First run must be stored.'

    $second = @(Save-PCFixerHistoryAndCompare -Report (New-Report 8 -Memory 30) -Path $path)
    Assert-HistoryTest (@(Read-PCFixerHistory -Path $path).Count -eq 2) 'Second run must be appended.'
    Assert-HistoryTest (@($second | Where-Object { $_.Alan -eq 'Genel durum' -and $_.Değişim -eq 'Kötüleşti' }).Count -eq 1) 'Verdict regression must be reported.'
    Assert-HistoryTest (@($second | Where-Object { $_.Alan -eq 'C: boş alan' -and $_.Değişim -eq 'Azaldı' }).Count -eq 1) 'Free space drop must be reported.'
    Assert-HistoryTest (@($second | Where-Object Alan -eq 'Kullanılabilir bellek').Count -eq 1) 'Large memory change must be reported.'

    $cancelled = New-Report 50; $cancelled.Cancelled = $true
    Assert-HistoryTest (@(Save-PCFixerHistoryAndCompare -Report $cancelled -Path $path).Count -eq 0 -and @(Read-PCFixerHistory -Path $path).Count -eq 2) 'Cancelled runs must not be recorded.'

    for ($i = 0; $i -lt 55; $i++) { $null = Add-PCFixerHistoryEntry -Snapshot (New-PCFixerHistorySnapshot -Report (New-Report 50)) -Path $path }
    Assert-HistoryTest (@(Read-PCFixerHistory -Path $path).Count -eq 50) 'History must be capped at 50 entries.'

    [IO.File]::WriteAllText($path, '{bozuk', [Text.Encoding]::UTF8)
    Assert-HistoryTest (@(Read-PCFixerHistory -Path $path).Count -eq 0) 'Corrupt history must read as empty.'
    Assert-HistoryTest ((ConvertTo-Json -InputObject (New-PCFixerHistorySnapshot -Report (New-Report 50)) -Depth 5) -notmatch 'Machine|User') 'Snapshot must not hold identifiers.'
}
finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }

Write-Host 'History tests passed (append, compare, cap, corrupt file, cancelled run).'
