param([switch]$Undo)

$ErrorActionPreference = 'Stop'
if (-not [Console]::IsInputRedirected -or -not [Console]::IsOutputRedirected) { exit 1 }
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'Modules\DisplayRefresh.ps1')

$mutex = [Threading.Mutex]::new($false, 'Local\PCFixerDisplayRefresh')
$owned = $false
$reader = [IO.StreamReader]::new([Console]::OpenStandardInput())
try {
    try { $owned = $mutex.WaitOne(0) }
    catch [Threading.AbandonedMutexException] { $owned = $true }
    if (-not $owned) { [Console]::WriteLine('Busy'); exit 0 }
    Initialize-PCFixerDisplayRefresh
    if ($Undo) { [Console]::WriteLine([PCFixer.DisplayRefresh]::UndoSaved()); exit 0 }
    if ([PCFixer.DisplayRefresh]::HasSavedUndo()) { [Console]::WriteLine('UndoPending'); exit 0 }
    $trial = [PCFixer.DisplayRefresh]::PreparePrimary()
    if (-not $trial) { [Console]::WriteLine('Skipped'); exit 0 }
    $screen = $trial.Screen
    [Console]::WriteLine(('Plan {0} {1} {2} {3}' -f [Math]::Round($screen.ActiveHz),$screen.MaxTestedHz,$screen.Width,$screen.Height))
    $request = $reader.ReadLineAsync()
    if (-not $request.Wait(10000) -or $request.Result -cne 'preview') { exit 0 }

    $decision = $reader.ReadLineAsync()
    $callbacks = @{
        Preview = { param($item) [PCFixer.DisplayRefresh]::Preview($item) }
        Save = { param($item) [PCFixer.DisplayRefresh]::Keep($item) }
        Restore = { param($item) [PCFixer.DisplayRefresh]::Restore($item) }
        Notify = { [Console]::WriteLine('Preview') }
        WaitForDecision = { if ($decision.Wait(15000)) { $decision.Result } }
    }
    [Console]::WriteLine((Invoke-PCFixerDisplayTrialSession -Trial $trial @callbacks))
}
finally {
    if ($owned) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
    $reader.Dispose()
}
