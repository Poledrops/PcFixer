#requires -Version 5.1
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot '..\Modules\Transactions.ps1')

function Assert-Equal {
    param($Expected, $Actual, [string]$Context)
    if ($Expected -ne $Actual) { throw "$Context expected '$Expected' but got '$Actual'." }
}

function Assert-Throws {
    param([scriptblock]$Action, [string]$Context)
    try {
        $null = & $Action
    } catch {
        return
    }
    throw "$Context did not throw."
}

$script:originalPlan = '381b4222-f694-41f0-9685-ff5bb260df2e'
$script:candidatePlan = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'
$script:otherPlan = 'a1841308-3541-4fab-bc81-f71556f20b4a'
$script:activePlan = $script:originalPlan
$script:checkpointCount = 0
$script:checkpointBlocked = $false
$script:failAfterWrite = $false
$script:isCompressed = $false
$script:logRetired = $false
$script:planReadsUntilExternalChange = 0
$script:history = [System.Collections.Generic.List[string]]::new()
$powerStep = @{ Kind = 'PowerPlan'; Before = $script:originalPlan; After = $script:candidatePlan }
$logStep = @{
    Kind = 'CompressWindowsLog'
    Path = 'C:\Windows\Logs\CBS\CbsPersist_20210101010101.log'
    Identity = 'Fake NTFS file identifier'
    Length = [long]12345
    LastWriteTicks = [long]98765
    Allocation = [long]16384
}

$fixtureParent = [System.IO.Path]::GetFullPath($PSScriptRoot)
$fixtureName = 'transaction-fixture-' + [guid]::NewGuid().ToString('N')
$fixtureRoot = [System.IO.Path]::Combine($fixtureParent, $fixtureName)
$null = [System.IO.Directory]::CreateDirectory($fixtureRoot)
$fixtureLock = [System.IO.File]::Open([System.IO.Path]::Combine($fixtureRoot, 'store.lock'), 'CreateNew', 'ReadWrite', 'None')
$store = [pscustomobject]@{ Root = $fixtureRoot; Lock = $fixtureLock; FileSecurity = $null }

try {
    Assert-Throws { Assert-PcfStorePath -Path $fixtureRoot -Directory } 'Unprotected directory'
    Assert-Throws {
        $secondLock = [System.IO.File]::Open($fixtureLock.Name, 'Open', 'ReadWrite', 'None')
        $secondLock.Dispose()
    } 'Exclusive store lock'
    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        $principal = [System.Security.Principal.WindowsPrincipal]::new($identity)
        if (-not $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)) {
            Assert-Throws { Use-PcfTransactionStore { } } 'Administrator-only store'
        }
    } finally {
        $identity.Dispose()
    }

    function Assert-PcfStorePath {
        param([string]$Path)
        if (-not [System.IO.File]::Exists($Path)) { throw "Test record does not exist: $Path" }
    }
    function Publish-PcfJournalIntent {
        param([string]$Prefix)
        [IO.File]::Move("$Prefix.staging", "$Prefix.intent.json")
    }
    function New-PcfRestoreCheckpoint {
        param([string]$Id)
        if ($script:checkpointBlocked) { throw 'Restore point unavailable.' }
        $script:checkpointCount++
        [pscustomobject]@{
            SequenceNumber = $script:checkpointCount
            Created = [datetimeoffset]::UtcNow.ToString('o')
        }
    }
    function Get-PcfActivePowerPlan {
        if ($script:planReadsUntilExternalChange -gt 0) {
            $script:planReadsUntilExternalChange--
            if ($script:planReadsUntilExternalChange -eq 0) { $script:activePlan = $script:candidatePlan }
        }
        $script:activePlan
    }
    function Set-PcfActivePowerPlan {
        param([string]$Id)
        $script:history.Add($Id)
        $script:activePlan = $Id
        if ($script:failAfterWrite -and $Id -eq $script:candidatePlan) { throw 'Failure after state change.' }
    }
    function Assert-PCFixerLogCompressionStep {
        param($Step)
        Assert-Equal $logStep.Identity $Step.Identity 'Compression identity'
        Assert-Equal $logStep.LastWriteTicks $Step.LastWriteTicks 'Compression modification timestamp'
        if ($script:isCompressed) { throw 'Test log is already compressed.' }
    }
    function Invoke-PCFixerLogCompressionStep {
        param($Step, [switch]$Undo, [scriptblock]$MarkAttempt)
        Assert-Equal $logStep.Allocation $Step.Allocation 'Compression retained allocation'
        Assert-Equal $logStep.Length $Step.Length 'Compression retained length'
        if (-not $Undo) { & $MarkAttempt }
        if ($Undo -and $script:logRetired) { return 'Retired' }
        $script:isCompressed = -not $Undo
    }

    Assert-Throws { Invoke-PcfTransaction $store -Description 'Unknown' -Steps @(@{ Kind = 'RunCommand' }) } 'Unknown kind'
    Assert-Equal 0 $script:checkpointCount 'Rejected kind leaves checkpoint untouched'

    $script:checkpointBlocked = $true
    Assert-Throws { Invoke-PcfTransaction $store -Description 'Missing checkpoint' -Steps @($powerStep) } 'Checkpoint guard'
    Assert-Equal 0 $script:history.Count 'Checkpoint failure leaves power untouched'
    Assert-Equal 0 @(Get-PcfTransactions $store).Count 'Checkpoint failure creates no journal intent'
    $script:checkpointBlocked = $false

    $trial = Invoke-PcfTransaction $store -Description 'Trial' -Steps @($powerStep) -Trial -Verify {
        $script:activePlan -eq $script:candidatePlan
    }
    Assert-Equal 'RolledBack' $trial.State 'Trial returns to original plan'
    Assert-Equal $script:originalPlan $script:activePlan 'Trial active plan'
    Assert-Equal 1 $trial.Checkpoint.SequenceNumber 'Checkpoint sequence'

    $script:failAfterWrite = $true
    Assert-Throws { Invoke-PcfTransaction $store -Description 'Partial power failure' -Steps @($powerStep) } 'Partial failure'
    Assert-Equal $script:originalPlan $script:activePlan 'Compensation after partial failure'
    $script:failAfterWrite = $false

    Assert-Throws {
        Invoke-PcfTransaction $store -Description 'Failed verification' -Steps @($logStep, $powerStep) -Verify { $false }
    } 'Failed verification'
    Assert-Equal $script:originalPlan $script:activePlan 'Power plan after failed verification'
    Assert-Equal $false $script:isCompressed 'Log after failed verification'

    $record = Invoke-PcfTransaction $store -Description 'Committed test' -Steps @($powerStep)
    Assert-Equal 'Committed' $record.State 'Committed transaction'
    Assert-Equal $script:candidatePlan $script:activePlan 'Committed active plan'
    $script:activePlan = $script:otherPlan
    Assert-Throws { Undo-PcfTransaction $store -Id $record.Id } 'Third-party plan conflict'
    Assert-Equal $script:otherPlan $script:activePlan 'Conflict preserves third-party plan'
    Assert-Equal 'Pending' (Get-PcfJournalRecord $store $record.Id).State 'Interrupted rollback remains pending'
    $script:activePlan = $script:candidatePlan
    $recovery = Repair-PcfTransactions $store
    Assert-Equal 'RolledBack' $recovery.State 'Recovery completes interrupted rollback'
    Assert-Equal $script:originalPlan $script:activePlan 'Active plan after recovery'
    Assert-Equal 'RolledBack' (Undo-PcfTransaction $store -Id $record.Id).State 'Repeating rollback is idempotent'

    $record = Invoke-PcfTransaction $store -Description 'Simulated crash before commit' -Steps @($powerStep)
    [System.IO.File]::Delete("$($record.Prefix).commit")
    Assert-Equal 'Pending' (Get-PcfJournalRecord $store $record.Id).State 'Write-ahead survives missing commit'
    $null = Repair-PcfTransactions $store
    Assert-Equal $script:originalPlan $script:activePlan 'Automatic recovery from incomplete apply'

    $record = Invoke-PcfTransaction $store -Description 'Compressed log' -Steps @($logStep) -Verify { $script:isCompressed }
    Assert-Equal 'Committed' $record.State 'Compression commit'
    Assert-Equal $true $script:isCompressed 'Compression active'
    $null = Undo-PcfTransaction $store -Id $record.Id
    Assert-Equal $false $script:isCompressed 'Compression rollback'

    $record = Invoke-PcfTransaction $store -Description 'Retired CBS log' -Steps @($logStep)
    $script:logRetired = $true
    $retired = Undo-PcfTransaction $store -Id $record.Id
    Assert-Equal 'RolledBack' $retired.State 'Retired Windows log does not block journal'
    Assert-Equal 1 $retired.RetiredStepIndices.Count 'Retirement persisted'
    Assert-Equal 0 $retired.RetiredStepIndices[0] 'Retired step index'
    $script:logRetired = $false
    $script:isCompressed = $false

    $beforeCount = $script:history.Count
    $script:planReadsUntilExternalChange = 2
    Assert-Throws { Invoke-PcfTransaction $store -Description 'Concurrent candidate selection' -Steps @($powerStep) } 'Final power preflight conflict'
    Assert-Equal $beforeCount $script:history.Count 'External candidate selection triggers no compensating write'
    Assert-Equal $script:candidatePlan $script:activePlan 'Externally selected candidate is preserved'
    $script:activePlan = $script:originalPlan

    $first = Invoke-PcfTransaction $store -Description 'First power plan' -Steps @($powerStep)
    $reverseStep = @{ Kind = 'PowerPlan'; Before = $script:candidatePlan; After = $script:originalPlan }
    $second = Invoke-PcfTransaction $store -Description 'Second power plan' -Steps @($reverseStep)
    Assert-Throws { Undo-PcfTransaction $store -Id $first.Id } 'Undo order for overlapping changes'
    Assert-Equal 'Committed' (Get-PcfJournalRecord $store $first.Id).State 'Incompatible undo leaves journal as committed'
    $null = Undo-PcfTransaction $store -Id $second.Id
    $null = Undo-PcfTransaction $store -Id $first.Id
    Assert-Equal $script:originalPlan $script:activePlan 'Overlapping transactions reversed in order'

    $orphanMarker = [System.IO.Path]::Combine($store.Root, "txn-$([guid]::NewGuid()).step.0")
    Write-PcfJournalRecord $store $orphanMarker
    Assert-Throws { Get-PcfTransactions $store } 'Orphaned mutation marker'

    'Transaction tests passed.'
} finally {
    $fixtureLock.Dispose()
    foreach ($fixtureFile in [System.IO.Directory]::EnumerateFiles($fixtureRoot)) {
        [System.IO.File]::Delete($fixtureFile)
    }
    [System.IO.Directory]::Delete($fixtureRoot)
}
