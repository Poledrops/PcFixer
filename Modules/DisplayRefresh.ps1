function Initialize-PCFixerDisplayRefresh {
    if (-not ('PCFixer.DisplayRefresh' -as [type])) {
        Add-Type -Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'Native\DisplayRefresh.cs') -ErrorAction Stop
    }
}

function Get-PCFixerDisplayRefresh {
    try {
        Initialize-PCFixerDisplayRefresh
        [PCFixer.DisplayRefresh]::GetScreens()
    }
    catch { Write-Verbose 'Windows ekran modları okunamadı.' }
}

function Write-PCFixerDisplayScreens {
    param([object[]]$Screens)
    Write-Host 'Ekran yenileme hızı' -ForegroundColor Cyan
    if (-not $Screens.Count) { Write-Host 'Etkin ekran modu okunamadı.'; return }
    $Screens | Format-Table Monitor,Primary,Width,Height,ActiveHz,MaxTestedHz,State -AutoSize | Out-Host
}

function Invoke-PCFixerDisplayTrialSession {
    param(
        $Trial, [scriptblock]$Preview, [scriptblock]$Save, [scriptblock]$Restore,
        [scriptblock]$Notify, [scriptblock]$WaitForDecision
    )
    $kept = $false
    $result = 'PreviewFailed'
    try {
        if (& $Preview $Trial) {
            $null = & $Notify
            $result = 'RolledBack'
            if ((& $WaitForDecision) -ceq 'keep') {
                $result = 'SaveFailed'
                $kept = & $Save $Trial
                if ($kept) { $result = 'Kept' }
            }
        }
    }
    catch { $result = 'TrialFailed' }
    finally {
        if (-not $kept) {
            try {
                if (-not (& $Restore $Trial)) { $result = 'RecoveryUnverified' }
            }
            catch { $result = 'RecoveryUnverified' }
        }
    }
    $result
}

function Start-PCFixerDisplayGuard {
    param([switch]$Undo)

    $guard = Join-Path (Split-Path -Parent $PSScriptRoot) 'Native\DisplayRefreshGuard.ps1'
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
    $start.Arguments = '-NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File "' + $guard + '"'
    if ($Undo) { $start.Arguments += ' -Undo' }
    $start.WorkingDirectory = [Environment]::SystemDirectory
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    [Diagnostics.Process]::Start($start)
}

function Invoke-PCFixerDisplayRefreshUndo {
    $process = Start-PCFixerDisplayGuard -Undo
    try {
        $null = $process.StandardError.ReadToEndAsync()
        $process.StandardInput.Close()
        $response = $process.StandardOutput.ReadLineAsync()
        if (-not $response.Wait(12000)) { throw 'Ekranı geri alma işlemi zamanında sonuç bildirmedi.' }
        switch -CaseSensitive ($response.Result) {
            'Undone' { [pscustomobject]@{ State = 'Undone'; Detail = 'Önceki ekran yenileme hızı doğrulandı ve geri alma kaydı kapatıldı.' } }
            'NoUndo' { [pscustomobject]@{ State = 'Skipped'; Detail = 'Bu Windows kullanıcısı için kaydedilmiş ekran denemesi yok.' } }
            'Busy' { throw 'Başka bir ekran işlemi etkin. Tamamlandıktan sonra yeniden deneyin.' }
            'UndoInvalid' { throw 'Ekran geri alma kaydı okunamadı. Önceki hızı Windows Gelişmiş ekran ayarlarından seçin.' }
            'UndoConflict' { throw 'Ekran bağlantısı, çözünürlük veya yenileme hızı değişmiş. Kayıt korundu. Özgün ekran düzeniyle yeniden deneyin.' }
            'RecoveryUnverified' { throw 'Önceki ekran ayarı doğrulanamadı. Kayıt korundu. Windows Gelişmiş ekran ayarlarını kontrol edin.' }
            default { throw 'Ekran geri alma işlemi doğrulanamadı.' }
        }
    }
    finally {
        if (-not $process.HasExited) { $null = $process.WaitForExit(2000) }
        $process.Dispose()
    }
}

function Invoke-PCFixerDisplayRefresh {
    param([scriptblock]$OnStop)
    if ([Console]::IsInputRedirected) { throw 'Ekran modu denemesi etkileşimli bir CMD oturumu gerektirir.' }
    $null = [Console]::KeyAvailable
    $process = Start-PCFixerDisplayGuard
    $null = $process.StandardError.ReadToEndAsync()
    $controlC = [Console]::TreatControlCAsInput
    try {
        $plan = $process.StandardOutput.ReadLineAsync()
        if (-not $plan.Wait(12000)) { throw 'Ekran tanısı zamanında hazır olmadı.' }
        if ($plan.Result -eq 'Skipped') {
            return [pscustomobject]@{ State = 'Skipped'; Detail = 'Birincil ekran için doğrulanmış daha yüksek mod yok.' }
        }
        if ($plan.Result -eq 'Busy') {
            return [pscustomobject]@{ State = 'Skipped'; Detail = 'Başka bir ekran modu denemesi etkin.' }
        }
        if ($plan.Result -eq 'UndoPending') {
            return [pscustomobject]@{ State = 'Skipped'; Detail = 'Önceki ekran denemesi kayıtlı. Geri almak için -Action DisplayRefresh -UndoDisplayRefresh kullanın.' }
        }
        if ($plan.Result -notmatch '\APlan (\d+) (\d+) (\d+) (\d+)\z') { throw 'Ekran modu denemesi hazırlanamadı.' }
        $oldHz, $newHz, $width, $height = $Matches[1], $Matches[2], $Matches[3], $Matches[4]
        [Console]::TreatControlCAsInput = $true
        while ([Console]::KeyAvailable) {
            if ([Console]::ReadKey($true).KeyChar -eq '0') {
                if ($OnStop) { $null = & $OnStop }
                return [pscustomobject]@{ State = 'Cancelled'; Detail = 'Ekran denemesi başlamadan durduruldu.' }
            }
        }
        Write-Host ("Birincil ekran {0}x{1} | {2} → {3} Hz deneniyor." -f $width,$height,$oldHz,$newHz) -ForegroundColor Cyan
        $process.StandardInput.WriteLine('preview')
        $process.StandardInput.Flush()
        $preview = $process.StandardOutput.ReadLineAsync()
        if (-not $preview.Wait(12000)) { throw 'Windows ekran denemesini zamanında doğrulamadı. Koruma işlemi özgün modu geri yüklemeyi deneyecek.' }
        $result = $preview.Result
        if ($result -eq 'Preview') {
            $reply = $process.StandardOutput.ReadLineAsync()
            $timer = [Diagnostics.Stopwatch]::StartNew()
            $readyForConfirmation = $false
            while (-not $reply.IsCompleted -and $timer.Elapsed.TotalSeconds -lt 15) {
                if ([Console]::KeyAvailable) {
                    $key = [Console]::ReadKey($true)
                    if ($key.Key -eq 'K' -and $readyForConfirmation) {
                        $process.StandardInput.WriteLine('keep')
                        $process.StandardInput.Flush()
                        break
                    }
                    if ($key.KeyChar -eq '0') {
                        if ($OnStop) { $null = & $OnStop }
                        break
                    }
                    if ($key.Key -eq 'Escape' -or ($key.Key -eq 'C' -and ($key.Modifiers -band [ConsoleModifiers]::Control))) { break }
                }
                elseif (-not $readyForConfirmation) {
                    Write-Host 'Görüntü düzgünse 15 saniye içinde K tuşuna basın. Esc veya 0 önceki moda döner.' -ForegroundColor Cyan
                    $readyForConfirmation = $true
                }
                Start-Sleep -Milliseconds 100
            }
            $process.StandardInput.Close()
            if (-not $reply.Wait(10000)) { throw 'Koruma işlemi ekranın son durumunu zamanında bildirmedi.' }
            $result = $reply.Result
        }
        switch ($result) {
            'Kept' { [pscustomobject]@{ State = 'Kept'; Detail = ("{0}x{1} çözünürlükte {2} Hz kaydedildi. Geri almak için -Action DisplayRefresh -UndoDisplayRefresh kullanın." -f $width,$height,$newHz) } }
            'RolledBack' { [pscustomobject]@{ State = 'RolledBack'; Detail = ("Önceki {0} Hz modu geri yüklendi." -f $oldHz) } }
            'RecoveryUnverified' { throw 'Önceki ekran ayarı doğrulanamadı. Windows Gelişmiş ekran ayarlarından özgün yenileme hızını seçin.' }
            { $_ -in @('PreviewFailed','SaveFailed','TrialFailed') } { throw 'Yeni ekran modu doğrulanamadı. Önceki mod korundu veya geri yüklendi.' }
            default { throw 'Ekran koruma işleminin sonucu okunamadı.' }
        }
    }
    finally {
        [Console]::TreatControlCAsInput = $controlC
        # Closing this pipe also cancels a preview if the controller is interrupted or exits.
        $process.StandardInput.Close()
        if (-not $process.HasExited) { $null = $process.WaitForExit(2000) }
        $process.Dispose()
    }
}
