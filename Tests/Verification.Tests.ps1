#requires -Version 5.1
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
. (Join-Path $PSScriptRoot '..\Modules\Verification.ps1')

function Assert-VerificationTest {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

$working = Join-Path $PSScriptRoot ('verification-fixture-' + [guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($working)
$fixture = Join-Path $working 'child test.ps1'
try {
    [IO.File]::WriteAllText($fixture, "[Console]::Write(('a' * 131072))" + [Environment]::NewLine +
        "[Console]::Error.Write(('b' * 131072))" + [Environment]::NewLine + 'exit 7')
    $bothChannels = Invoke-PCFixerVerificationChild -ScriptPath $fixture -TimeoutMilliseconds 15000
    $drained = $bothChannels.Status -eq 'Failed' -and $bothChannels.ExitCode -eq 7 -and $bothChannels.Output.Length -eq 131072
    Assert-VerificationTest $drained 'Concurrent stdout and stderr did not drain with the expected exit code.'
    Assert-VerificationTest ($bothChannels.Detail.Length -le 2001 -and $bothChannels.Detail.StartsWith('bb')) 'Large stderr must be included in diagnostics with a bounded length.'

    [IO.File]::WriteAllText($fixture, "throw 'Verification fixture failed'")
    $failure = Invoke-PCFixerVerificationChild -ScriptPath $fixture -TimeoutMilliseconds 15000
    Assert-VerificationTest ($failure.Status -eq 'Failed' -and $failure.ExitCode -eq 1 -and
        $failure.Detail -match 'Verification fixture failed') 'A PowerShell error must remain visible in the failure detail.'

    [IO.File]::WriteAllText($fixture, 'exit 7')
    $noErrorText = Invoke-PCFixerVerificationChild -ScriptPath $fixture -TimeoutMilliseconds 15000
    Assert-VerificationTest ($noErrorText.ExitCode -eq 7 -and $noErrorText.Detail) 'A silent failure must still have a diagnostic.'

    [IO.File]::WriteAllText($fixture, 'Start-Sleep -Seconds 20')
    $timeout = Invoke-PCFixerVerificationChild -ScriptPath $fixture -TimeoutMilliseconds 1500
    Assert-VerificationTest ($timeout.Status -eq 'TimedOut' -and $timeout.Seconds -lt 10) 'Timeout should end the owned child without waiting for its sleep.'
}
finally {
    [IO.File]::Delete($fixture)
    [IO.Directory]::Delete($working, $false)
}

function Get-PCFixerCompatibility {
    [pscustomobject]@{ IsAdministrator = $false; WindowsFamily = 'Windows 11'; BuildNumber = 26300; PowerShellVersion = '5.1' }
}
$script:simulateInvalidJson = $false
function Invoke-PCFixerVerificationChild {
    param([string]$ScriptPath, [string]$Arguments)

    $output = $null
    if ($Arguments -like '*FullAudit*') {
        $output = '{"Profile":{},"Health":{"Defender":{"Availability":"Available"},"Firewall":{"Availability":"Available"},"Reliability":{"Availability":"Available"},"WindowsUpdate":{"State":"NotReported"}},"StorageHealth":{"PhysicalDisks":{"InventoryState":"Available"},"BitLocker":{"SourceState":"Unavailable"},"SystemRestore":{"SourceState":"Unavailable"}}}'
    }
    elseif ($Arguments -like '*Performance*') {
        $output = if ($script:simulateInvalidJson) { 'broken' } else { '{"Samples":[{},{}],"UnavailableCounters":[]}' }
    }
    elseif ($Arguments -like '*Gaming*') {
        $output = '{"Graphics":{"Direct3DDefaultAdapter":{},"Vulkan":{"State":"Observed"},"HagsEffectiveState":"ReportedByWddm"},"Thermal":{"State":"Partial"},"Summary":[{},{},{},{}],"UnavailableCounters":[]}'
    }
    [pscustomobject]@{ Status = 'Passed'; ExitCode = 0; Seconds = 1; Detail = $null; Output = $output }
}

$report = Invoke-PCFixerVerification
Assert-VerificationTest ($report.Status -eq 'Partial' -and $report.TestsPassed -eq 19) 'An unavailable live provider must not appear as a failing test or a complete run.'
Assert-VerificationTest ('Troubleshoot' -in $report.Tests.Test) 'Verification must include guided troubleshooting tests.'
Assert-VerificationTest ('NativeProgress' -in $report.Tests.Test) 'Verification must include the native tool output tests.'
Assert-VerificationTest ('Ai' -in $report.Tests.Test) 'Verification must include the AI diagnosis tests.'
Assert-VerificationTest ($report.LiveChecks[0].Status -eq 'Partial' -and $report.LiveChecks[1].Status -eq 'Passed') 'Live provider and counter states should be distinct.'
Assert-VerificationTest ($report.LiveChecks[2].Check -eq 'Gaming' -and $report.LiveChecks[2].Status -eq 'Passed') 'Verification must check the live gaming path.'
$script:simulateInvalidJson = $true
$report = Invoke-PCFixerVerification
Assert-VerificationTest ($report.Status -eq 'Failed' -and $report.LiveChecks[1].Status -eq 'Failed') 'An invalid live report must fail verification.'
Write-Host 'Verification tests passed (process isolation, large output, timeout, partial providers and invalid JSON).'
