#requires -Version 5.1
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
$project = Split-Path -Parent $PSScriptRoot
. (Join-Path $project 'Modules\DisplayRefresh.ps1')

function Assert-DisplayTest {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

$fixture = @{
    PreviewAccepted = $true; SaveAccepted = $true; RestoreAccepted = $true; Decision = $null
    Calls = [Collections.Generic.List[string]]::new()
}
$callbacks = @{
    Preview = { param($item) $item.Calls.Add('preview'); $item.PreviewAccepted }
    Save = { param($item) $item.Calls.Add('save'); $item.SaveAccepted }
    Restore = { param($item) $item.Calls.Add('restore'); $item.RestoreAccepted }
    Notify = { $fixture.Calls.Add('notify') }
    WaitForDecision = { $fixture.Decision }
}

$result = Invoke-PCFixerDisplayTrialSession -Trial $fixture @callbacks
Assert-DisplayTest ($result -eq 'RolledBack' -and ($fixture.Calls -join ',') -eq 'preview,notify,restore') 'A timeout or disconnected controller must restore the temporary mode.'
$fixture.Calls.Clear()
$fixture.Decision = 'keep'
$result = Invoke-PCFixerDisplayTrialSession -Trial $fixture @callbacks
Assert-DisplayTest ($result -eq 'Kept' -and ($fixture.Calls -join ',') -eq 'preview,notify,save') 'Only a verified keep may write a persistent mode.'
$fixture.Calls.Clear()
$fixture.SaveAccepted = $false
$result = Invoke-PCFixerDisplayTrialSession -Trial $fixture @callbacks
Assert-DisplayTest ($result -eq 'SaveFailed' -and ($fixture.Calls -join ',') -eq 'preview,notify,save,restore') 'A failed persistent write must invoke restoration.'
$fixture.Calls.Clear()
$fixture.PreviewAccepted = $false
$result = Invoke-PCFixerDisplayTrialSession -Trial $fixture @callbacks
Assert-DisplayTest ($result -eq 'PreviewFailed' -and ($fixture.Calls -join ',') -eq 'preview,restore') 'A failed preview must also recover possible partial changes.'
$fixture.RestoreAccepted = $false
$result = Invoke-PCFixerDisplayTrialSession -Trial $fixture @callbacks
Assert-DisplayTest ($result -eq 'RecoveryUnverified') 'An unverified recovery must be reported.'

Initialize-PCFixerDisplayRefresh
$nativeType = [PCFixer.DisplayRefresh]
$validateRecord = $nativeType.GetMethod('ValidateUndoRecord', [Reflection.BindingFlags]'NonPublic,Static')
$validRecord = [string[]]@('1',('A' * 44),('B' * 44),'1920x1080','1920/1080/0/0/0/32/0/0','60','120')
$arguments = [object[]]@($validRecord,[uint32]0,[uint32]0)
Assert-DisplayTest ($validateRecord.Invoke($null,$arguments) -and $arguments[1] -eq 60 -and $arguments[2] -eq 120) 'The recovery record must preserve the original and accepted rates.'
$validRecord[6] = '25'
Assert-DisplayTest (-not $validateRecord.Invoke($null,$arguments)) 'Invalid saved rates must be rejected before changing the screen.'
$binding = [Reflection.BindingFlags]'NonPublic,Static'
$modeType = $nativeType.GetNestedType('Mode', [Reflection.BindingFlags]::NonPublic)
function New-DisplayModeFixture {
    param([uint32]$Width, [uint32]$Height, [uint32]$Hz, [uint32]$Rotation = 0)
    $mode = [Activator]::CreateInstance($modeType)
    $fields = @{ Width = $Width; Height = $Height; Frequency = $Hz; BitsPerPixel = [uint32]32; Fields = [uint32]0x007c0000; Orientation = $Rotation }
    foreach ($field in $fields.GetEnumerator()) { $modeType.GetField($field.Key).SetValue($mode, $field.Value) }
    $mode
}
$fixtureModes = @(
    (New-DisplayModeFixture 1920 1080 60)
    (New-DisplayModeFixture 1280 720 240)
    (New-DisplayModeFixture 1920 1080 120)
    (New-DisplayModeFixture 1920 1080 144 1)
    (New-DisplayModeFixture 1920 1080 120)
)
$nativeModes = [Array]::CreateInstance($modeType, $fixtureModes.Count)
for ($index = 0; $index -lt $fixtureModes.Count; $index++) { $nativeModes.SetValue($fixtureModes[$index], $index) }
$compatible = @($nativeType.GetMethod('CompatibleModesDescending', $binding).Invoke($null, @($fixtureModes[0], $nativeModes)))
Assert-DisplayTest (($compatible.Frequency -join ',') -eq '120,60') 'The highest candidate must preserve resolution and rotation and exclude duplicate rates.'

$before = @([PCFixer.DisplayRefresh]::GetScreens())
$after = @([PCFixer.DisplayRefresh]::GetScreens())
Assert-DisplayTest ($before.Count -eq $after.Count) 'Testing available modes must preserve the output layout.'
foreach ($screen in $before) {
    $sameScreen = $after | Where-Object Device -eq $screen.Device | Select-Object -First 1
    Assert-DisplayTest ($screen.Width -gt 0 -and $screen.Height -gt 0 -and $screen.ActiveHz -gt 1) 'A detected screen must have plausible dimensions and refresh.'
    Assert-DisplayTest ($sameScreen.Width -eq $screen.Width -and $sameScreen.Height -eq $screen.Height -and
        [Math]::Abs($sameScreen.ActiveHz - $screen.ActiveHz) -lt 1) 'The read-only scan must not change refresh or resolution.'
}

$folder = Join-Path $PSScriptRoot ('display-guard-fixture-' + [guid]::NewGuid().ToString('N'))
$nativeFolder = Join-Path $folder 'Native'
$moduleFolder = Join-Path $folder 'Modules'
$null = [IO.Directory]::CreateDirectory($nativeFolder)
$null = [IO.Directory]::CreateDirectory($moduleFolder)
$guardPath = Join-Path $nativeFolder 'DisplayRefreshGuard.ps1'
$sourcePath = Join-Path $nativeFolder 'DisplayRefresh.cs'
$modulePath = Join-Path $moduleFolder 'DisplayRefresh.ps1'
try {
    $guardScript = [IO.File]::ReadAllText((Join-Path $project 'Native\DisplayRefreshGuard.ps1')).Replace(
        'Local\PCFixerDisplayRefresh', ('Local\' + [IO.Path]::GetFileName($folder)))
    [IO.File]::WriteAllText($guardPath, $guardScript)
    [IO.File]::Copy((Join-Path $project 'Modules\DisplayRefresh.ps1'), $modulePath)
    [IO.File]::WriteAllText($sourcePath, @'
using System;
namespace PCFixer {
    public static class DisplayRefresh {
        public sealed class ScreenInfo {
            public int ActiveHz = 60, MaxTestedHz = 120, Width = 1920, Height = 1080;
        }
        public sealed class Trial { public ScreenInfo Screen = new ScreenInfo(); }
        public static bool HasSavedUndo() { return false; }
        public static string UndoSaved() { Console.Error.WriteLine("undo"); return "Undone"; }
        public static Trial PreparePrimary() { return new Trial(); }
        public static bool Preview(Trial trial) { Console.Error.WriteLine("preview"); return true; }
        public static bool Keep(Trial trial) { Console.Error.WriteLine("keep"); return true; }
        public static bool Restore(Trial trial) { Console.Error.WriteLine("restore"); return true; }
    }
}
'@)
    foreach ($keep in @($false,$true)) {
        $start = [Diagnostics.ProcessStartInfo]::new()
        $start.FileName = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
        $start.Arguments = '-NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File "' + $guardPath + '"'
        $start.UseShellExecute = $false
        $start.CreateNoWindow = $true
        $start.RedirectStandardInput = $true
        $start.RedirectStandardOutput = $true
        $start.RedirectStandardError = $true
        $guard = [Diagnostics.Process]::Start($start)
        try {
            $errors = $guard.StandardError.ReadToEndAsync()
            $plan = $guard.StandardOutput.ReadLineAsync()
            Assert-DisplayTest ($plan.Wait(12000) -and $plan.Result -eq 'Plan 60 120 1920 1080') 'The guard must announce the plan before applying it.'
            $guard.StandardInput.WriteLine('preview')
            $guard.StandardInput.Flush()
            $preview = $guard.StandardOutput.ReadLineAsync()
            Assert-DisplayTest ($preview.Wait(5000) -and $preview.Result -eq 'Preview') 'The guard must acknowledge a successful preview.'
            if ($keep) { $guard.StandardInput.WriteLine('keep') }
            $guard.StandardInput.Close()
            $reply = $guard.StandardOutput.ReadLineAsync()
            $expected = if ($keep) { 'Kept' } else { 'RolledBack' }
            Assert-DisplayTest ($reply.Wait(5000) -and $reply.Result -eq $expected) 'The guard must restore on a closed pipe and save only with an explicit keep.'
            Assert-DisplayTest ($guard.WaitForExit(3000) -and $guard.ExitCode -eq 0 -and $errors.Wait(1000)) 'The guard must exit cleanly.'
            $expectedLog = if ($keep) { 'preview,keep' } else { 'preview,restore' }
            Assert-DisplayTest ((($errors.Result.Trim() -split '\r?\n') -join ',') -eq $expectedLog) 'The guard must dispatch only the verified lifecycle actions.'
        }
        finally {
            if (-not $guard.HasExited) { $guard.Kill(); $null = $guard.WaitForExit(3000) }
            $guard.Dispose()
        }
    }
    & {
        . $modulePath
        $undone = Invoke-PCFixerDisplayRefreshUndo
        Assert-DisplayTest ($undone.State -eq 'Undone') 'The undo command must reach the same protected subprocess.'
    }
}
finally {
    foreach ($file in @($guardPath,$sourcePath,$modulePath)) { [IO.File]::Delete($file) }
    foreach ($directory in @($nativeFolder,$moduleFolder,$folder)) { [IO.Directory]::Delete($directory, $false) }
}

Write-Host 'Display refresh tests passed (mode selection, read-only Win32 audit, and guard confirmation and rollback).'
