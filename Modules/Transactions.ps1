# Windows PowerShell 5.1
$script:PcfAdministratorSid = 'S-1-5-32-544'
$script:PcfSystemSid = 'S-1-5-18'
$script:PcfTrustedInstallerSid = 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464'
$script:PcfSidType = [System.Security.Principal.SecurityIdentifier]

function Assert-PcfStorePath {
    param([string]$Path, [switch]$Directory, [switch]$Parent)

    $attributes = [System.IO.File]::GetAttributes($Path)
    if (($attributes -band [System.IO.FileAttributes]::ReparsePoint) -or
        ([bool]($attributes -band [System.IO.FileAttributes]::Directory) -ne [bool]$Directory)) {
        throw "Güvenli olmayan PCFixer depo yolu: $Path"
    }

    $sections = [System.Security.AccessControl.AccessControlSections]'Access, Owner'
    if ($Directory) {
        $security = [System.IO.Directory]::GetAccessControl($Path, $sections)
    } else {
        $security = [System.IO.File]::GetAccessControl($Path, $sections)
    }

    $descriptor = [System.Security.AccessControl.RawSecurityDescriptor]::new(
        $security.GetSecurityDescriptorBinaryForm(), 0)
    $rules = $security.GetAccessRules($true, $true, $script:PcfSidType)
    if ($null -eq $descriptor.DiscretionaryAcl -or $descriptor.DiscretionaryAcl.Count -ne $rules.Count) {
        throw "PCFixer depo yolunun erişim listesi doğrulanamadı: $Path"
    }
    $allowedSids = @($script:PcfAdministratorSid, $script:PcfSystemSid)
    if ($Parent) {
        $allowedSids += $script:PcfTrustedInstallerSid
    }
    if ($security.GetOwner($script:PcfSidType).Value -notin $allowedSids) {
        throw "PCFixer depo yolunun sahibi doğrulanamadı: $Path"
    }

    $rights = [System.Security.AccessControl.FileSystemRights]
    $parentMutation = [int]($rights::Delete -bor $rights::DeleteSubdirectoriesAndFiles -bor
        $rights::ChangePermissions -bor $rights::TakeOwnership) -bor 0x10000000
    $adminFullAccess = $false
    $systemFullAccess = $false
    foreach ($rule in $rules) {
        $appliesHere = -not ($rule.PropagationFlags -band [System.Security.AccessControl.PropagationFlags]::InheritOnly)
        $allowed = $rule.IdentityReference.Value -in $allowedSids
        if ($Parent) {
            if ($appliesHere -and -not $allowed -and
                $rule.AccessControlType -eq 'Allow' -and ([int]$rule.FileSystemRights -band $parentMutation)) {
                throw "PCFixer deposunun üst dizini ayrıcalıksız kullanıcılar tarafından değiştirilebilir: $Path"
            }
            continue
        }

        if (-not $allowed -or $rule.AccessControlType -ne 'Allow') {
            throw "PCFixer deposunun erişim izinleri beklenen sınırların dışında: $Path"
        }
        if ($appliesHere -and ($rule.FileSystemRights -band $rights::FullControl) -eq $rights::FullControl) {
            $adminFullAccess = $adminFullAccess -or ($rule.IdentityReference.Value -eq $script:PcfAdministratorSid)
            $systemFullAccess = $systemFullAccess -or ($rule.IdentityReference.Value -eq $script:PcfSystemSid)
        }
    }

    if (-not $Parent -and (-not $security.AreAccessRulesProtected -or -not $adminFullAccess -or -not $systemFullAccess)) {
        throw "PCFixer deposunun korumalı izinleri doğrulanamadı: $Path"
    }
}

function New-PcfStoreFile {
    param(
        [string]$Path,
        [System.IO.FileMode]$Mode,
        [System.Security.AccessControl.FileSecurity]$Security
    )

    [System.IO.FileStream]::new(
        $Path, $Mode, [System.Security.AccessControl.FileSystemRights]::ReadData -bor
            [System.Security.AccessControl.FileSystemRights]::WriteData,
        [System.IO.FileShare]::None, 4096, [System.IO.FileOptions]::WriteThrough, $Security)
}

function Use-PcfTransactionStore {
    param([Parameter(Mandatory)][scriptblock]$Action)

    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        $principal = [System.Security.Principal.WindowsPrincipal]::new($identity)
        if (-not $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)) {
            throw 'Bu işlem için yönetici yetkisi gerekiyor.'
        }
    } finally {
        $identity.Dispose()
    }

    $programData = [Environment]::GetFolderPath([Environment+SpecialFolder]::CommonApplicationData)
    if ($programData -notmatch '^[A-Za-z]:\\[^:]+$' -or $programData -ne [System.IO.Path]::GetFullPath($programData)) {
        throw 'Windows ProgramData konumu yerel ve doğrulanabilir bir yol değil.'
    }
    $drive = [System.IO.DriveInfo]::new([System.IO.Path]::GetPathRoot($programData))
    if ($drive.DriveType -ne 'Fixed' -or $drive.DriveFormat -ne 'NTFS') {
        throw 'İşlem günlüğü için yerel bir NTFS birimi gerekiyor.'
    }
    $parents = [System.Collections.Generic.Stack[string]]::new()
    $ancestor = [System.IO.DirectoryInfo]::new($programData)
    while ($null -ne $ancestor) {
        $parents.Push($ancestor.FullName)
        $ancestor = $ancestor.Parent
    }
    foreach ($parentPath in $parents) {
        Assert-PcfStorePath -Path $parentPath -Directory -Parent
    }
    # NTFS cannot assign a reparse point to a nonempty directory.
    # This protected child keeps ProgramData nonempty across the creation check.
    Assert-PcfStorePath -Path ([System.IO.Path]::Combine($programData, 'Microsoft')) -Directory -Parent
    Assert-PcfStorePath -Path $programData -Directory -Parent

    $root = [System.IO.Path]::Combine($programData, 'PCFixer')
    if (-not [System.IO.Directory]::Exists($root)) {
        $directorySecurity = [System.Security.AccessControl.DirectorySecurity]::new()
        $directorySecurity.SetSecurityDescriptorSddlForm('O:BAG:BAD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)')
        $null = [System.IO.Directory]::CreateDirectory($root, $directorySecurity)
    }
    Assert-PcfStorePath -Path $root -Directory

    $fileSecurity = [System.Security.AccessControl.FileSecurity]::new()
    $fileSecurity.SetSecurityDescriptorSddlForm('O:BAG:BAD:P(A;;FA;;;SY)(A;;FA;;;BA)')
    $lockPath = [System.IO.Path]::Combine($root, 'store.lock')
    try {
        if (-not [System.IO.File]::Exists($lockPath)) {
            $initialLock = New-PcfStoreFile -Path $lockPath -Mode CreateNew -Security $fileSecurity
            $initialLock.Dispose()
        }
        Assert-PcfStorePath -Path $lockPath
        $lock = [System.IO.File]::Open($lockPath, 'Open', 'ReadWrite', 'None')
    } catch {
        throw "PCFixer işlem deposu açılamadı. Başka bir PCFixer işlemi çalışıyor olabilir. $($_.Exception.Message)"
    }
    try {
        & $Action ([pscustomobject]@{ Root = $root; Lock = $lock; FileSecurity = $fileSecurity })
    } finally {
        $lock.Dispose()
    }
}

function Assert-PcfTransactionStore {
    param($Store)

    if ($null -eq $Store -or $Store.Lock -isnot [System.IO.FileStream] -or
        -not $Store.Lock.CanWrite -or
        $Store.Lock.Name -ne [System.IO.Path]::Combine($Store.Root, 'store.lock')) {
        throw 'PCFixer işlem deposu için geçerli bir kilit gerekiyor.'
    }
}

function Write-PcfJournalRecord {
    param($Store, [string]$Path, [byte[]]$Bytes = @())

    $stream = New-PcfStoreFile -Path $Path -Mode CreateNew -Security $Store.FileSecurity
    try {
        $stream.Write($Bytes, 0, $Bytes.Length)
        $stream.Flush($true)
    } finally {
        $stream.Dispose()
    }
}

function Test-PcfJournalMarker {
    param([string]$Path)

    try {
        $null = [System.IO.File]::GetAttributes($Path)
    } catch [System.IO.FileNotFoundException] {
        return $false
    }
    Assert-PcfStorePath -Path $Path
    if ([System.IO.FileInfo]::new($Path).Length -ne 0) {
        throw "İşlem günlüğü işareti bozuk: $Path"
    }
    return $true
}

function Publish-PcfJournalIntent {
    param([string]$Prefix)
    Assert-PcfStorePath -Path "$Prefix.staging"
    [PCFixer.JournalFiles]::PublishIntent($Prefix)
}

function ConvertTo-PcfPlanId {
    param([string]$Id)

    $value = [guid]::Empty
    if (-not [guid]::TryParseExact($Id, 'D', [ref]$value) -or $value -eq [guid]::Empty) {
        throw 'Güç planı kimliği geçersiz.'
    }
    return $value.ToString('D')
}

function Get-PcfActivePowerPlan {
    $powercfg = [System.IO.Path]::Combine([Environment]::SystemDirectory, 'powercfg.exe')
    $output = & $powercfg /getactivescheme
    $exitCode = $LASTEXITCODE
    $match = [regex]::Match(($output -join "`n"), '(?i)\b[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\b')
    if ($exitCode -ne 0 -or -not $match.Success) {
        throw "Etkin güç planı okunamadı. Çıkış kodu $exitCode."
    }
    ConvertTo-PcfPlanId $match.Value
}

function Set-PcfActivePowerPlan {
    param([string]$Id)

    $plan = ConvertTo-PcfPlanId $Id
    $powercfg = [System.IO.Path]::Combine([Environment]::SystemDirectory, 'powercfg.exe')
    $null = & $powercfg /setactive $plan
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0 -or (Get-PcfActivePowerPlan) -ne $plan) {
        throw "Güç planı etkinleştirilemedi. Çıkış kodu $exitCode."
    }
}

function New-PcfRestoreCheckpoint {
    param([string]$Id)

    $description = "PCFixer $Id"
    Microsoft.PowerShell.Management\Checkpoint-Computer -Description $description -RestorePointType MODIFY_SETTINGS -ErrorAction Stop -WarningAction Stop
    $matches = @(Microsoft.PowerShell.Management\Get-ComputerRestorePoint -ErrorAction Stop |
        Where-Object { $_.Description -ceq $description })
    if ($matches.Count -ne 1 -or $matches[0].SequenceNumber -le 0) {
        throw 'Yeni Windows geri yükleme noktası doğrulanamadı. Sistem değişikliği başlatılmadı.'
    }
    $created = [System.Management.ManagementDateTimeConverter]::ToDateTime($matches[0].CreationTime)
    [pscustomobject]@{
        SequenceNumber = [long]$matches[0].SequenceNumber
        Created = $created.ToUniversalTime().ToString('o')
    }
}

function ConvertTo-PcfSteps {
    param([object[]]$Steps)

    if ($Steps.Count -lt 1 -or $Steps.Count -gt 32) {
        throw 'Bir işlem günlüğünde 1 ile 32 arasında adım bulunmalıdır.'
    }
    $paths = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $powerStepSeen = $false
    foreach ($step in $Steps) {
        if ($step.Kind -isnot [string]) { throw 'Her işlem adımı için tek bir geçerli tür gerekir.' }
        switch -CaseSensitive ($step.Kind) {
            'PowerPlan' {
                $before = ConvertTo-PcfPlanId $step.Before
                $after = ConvertTo-PcfPlanId $step.After
                if ($powerStepSeen -or $before -eq $after) {
                    throw 'İşlemde en fazla bir farklı güç planı değişikliği olabilir.'
                }
                $powerStepSeen = $true
                [pscustomobject]@{ Kind = 'PowerPlan'; Before = $before; After = $after }
            }
            'CompressWindowsLog' {
                $path = [string]$step.Path
                $identity = [string]$step.Identity
                $length = [long]$step.Length
                $lastWriteTicks = [long]$step.LastWriteTicks
                $allocation = [long]$step.Allocation
                if ([string]::IsNullOrWhiteSpace($path) -or -not $paths.Add($path) -or
                    [string]::IsNullOrWhiteSpace($identity) -or $length -le 0 -or
                    $lastWriteTicks -le 0 -or $allocation -le 0) {
                    throw 'Windows günlük dosyası işlem bilgileri geçersiz.'
                }
                [pscustomobject]@{
                    Kind = 'CompressWindowsLog'
                    Path = $path
                    Identity = $identity
                    Length = $length
                    LastWriteTicks = $lastWriteTicks
                    Allocation = $allocation
                }
            }
            default { throw 'PCFixer işlem adımı desteklenmiyor.' }
        }
    }
}

function Assert-PcfStepReady {
    param($Step)

    switch ($Step.Kind) {
        'PowerPlan' {
            if ((Get-PcfActivePowerPlan) -ne $Step.Before) {
                throw 'Etkin güç planı analizden sonra değişti. Yeniden ölçüm gerekiyor.'
            }
        }
        'CompressWindowsLog' { $null = Assert-PCFixerLogCompressionStep -Step $Step }
        default { throw 'PCFixer işlem adımı desteklenmiyor.' }
    }
}

function Invoke-PcfJournalStep {
    param($Step, [switch]$Undo, [scriptblock]$MarkAttempt)

    if (-not $Undo -and $null -eq $MarkAttempt) { throw 'Yazma öncesi işlem işareti bulunamadı.' }

    switch ($Step.Kind) {
        'PowerPlan' {
            if (-not $Undo) {
                Assert-PcfStepReady $Step
                & $MarkAttempt
                Set-PcfActivePowerPlan $Step.After
                return
            }
            $current = Get-PcfActivePowerPlan
            if ($current -eq $Step.Before) { return }
            if ($current -ne $Step.After) {
                throw 'Üçüncü bir güç planı etkin. Çakışmayı gidermek için işlemin önceki veya denenen planını seçin.'
            }
            Set-PcfActivePowerPlan $Step.Before
        }
        'CompressWindowsLog' { Invoke-PCFixerLogCompressionStep -Step $Step -Undo:$Undo -MarkAttempt $MarkAttempt }
        default { throw 'PCFixer işlem adımı desteklenmiyor.' }
    }
}

function Get-PcfJournalRecord {
    param($Store, [string]$Id)

    $value = [guid]::Empty
    if (-not [guid]::TryParseExact($Id, 'D', [ref]$value) -or $value -eq [guid]::Empty) {
        throw 'İşlem kimliği geçersiz.'
    }
    $id = $value.ToString('D')
    $prefix = [System.IO.Path]::Combine($Store.Root, "txn-$id")
    $path = "$prefix.intent.json"
    Assert-PcfStorePath -Path $path
    if ([System.IO.FileInfo]::new($path).Length -gt 131072) {
        throw "İşlem günlüğü boyutu geçersiz: $id"
    }
    $record = Microsoft.PowerShell.Utility\ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($path)) -ErrorAction Stop
    $created = [datetimeoffset]::MinValue
    if ($record.Version -ne 1 -or $record.Id -cne $id -or
        $record.Description -isnot [string] -or $record.Description.Length -lt 1 -or $record.Description.Length -gt 160 -or
        $record.Checkpoint.SequenceNumber -le 0 -or
        -not [datetimeoffset]::TryParse([string]$record.Checkpoint.Created, [ref]$created) -or
        $record.Trial -isnot [bool]) {
        throw "İşlem günlüğü verileri geçersiz: $id"
    }
    $record.Steps = @(ConvertTo-PcfSteps -Steps @($record.Steps))

    $record | Add-Member -NotePropertyName Prefix -NotePropertyValue $prefix
    $attempted = 0
    for ($index = 0; $index -lt $record.Steps.Count; $index++) {
        if (Test-PcfJournalMarker "$prefix.step.$index") {
            if ($index -ne $attempted) {
                throw "İşlem günlüğünün adım sırası geçersiz: $id"
            }
            $attempted++
        }
    }
    $committed = Test-PcfJournalMarker "$prefix.commit"
    $undoRequested = Test-PcfJournalMarker "$prefix.undo"
    $rolledBack = Test-PcfJournalMarker "$prefix.rolledback"
    $retired = @(for ($index = 0; $index -lt $record.Steps.Count; $index++) {
        if (Test-PcfJournalMarker "$prefix.retired.$index") {
            if (-not $undoRequested -or $index -ge $attempted -or $record.Steps[$index].Kind -ne 'CompressWindowsLog') {
                throw "Dosya emeklilik kaydı geçersiz: $id"
            }
            $index
        }
    })
    if (($rolledBack -and -not $undoRequested) -or
        ($committed -and ($record.Trial -or $attempted -ne $record.Steps.Count))) {
        throw "İşlem günlüğünün durumu geçersiz: $id"
    }
    $state = 'Pending'
    if ($rolledBack) {
        $state = 'RolledBack'
    } elseif ($committed -and -not $undoRequested) {
        $state = 'Committed'
    }
    $record | Add-Member -NotePropertyName State -NotePropertyValue $state
    $record | Add-Member -NotePropertyName Attempted -NotePropertyValue $attempted
    $record | Add-Member -NotePropertyName RetiredStepIndices -NotePropertyValue $retired
    $record
}

function Get-PcfTransactions {
    param($Store)

    Assert-PcfTransactionStore $Store
    $intents = [System.Collections.Generic.HashSet[string]]::new()
    $markers = [System.Collections.Generic.HashSet[string]]::new()
    foreach ($path in [System.IO.Directory]::EnumerateFileSystemEntries($Store.Root, 'txn-*')) {
        $match = [regex]::Match([System.IO.Path]::GetFileName($path),
            '^txn-([0-9a-f-]{36})\.(intent\.json|staging|(?:step|retired)\.[0-9]+|commit|undo|rolledback)$')
        if (-not $match.Success) { throw "İşlem günlüğü adı geçersiz: $path" }
        $entryId = $match.Groups[1].Value
        switch ($match.Groups[2].Value) {
            'intent.json' { $null = $intents.Add($entryId) }
            'staging' { }
            default { $null = $markers.Add($entryId) }
        }
    }
    foreach ($entryId in $markers) {
        if (-not $intents.Contains($entryId)) {
            throw "İşlem günlüğünün ilk kaydı eksik: $entryId"
        }
    }
    foreach ($entryId in $intents) {
        Get-PcfJournalRecord $Store $entryId
    }
}

function Assert-PcfUndoOrder {
    param($Store, $Record)

    $laterRecords = Get-PcfTransactions $Store | Where-Object {
        $_.Checkpoint.SequenceNumber -gt $Record.Checkpoint.SequenceNumber -and $_.State -ne 'RolledBack'
    }
    foreach ($laterRecord in $laterRecords) {
        foreach ($step in $Record.Steps) {
            foreach ($laterStep in $laterRecord.Steps) {
                if ($step.Kind -eq $laterStep.Kind -and ($step.Kind -eq 'PowerPlan' -or
                    $step.Path -eq $laterStep.Path)) {
                    throw "Aynı ayara dokunan daha yeni $($laterRecord.Id) işlemini önce geri alın."
                }
            }
        }
    }
}

function Undo-PcfTransaction {
    param($Store, [Parameter(Mandatory)][string]$Id)

    Assert-PcfTransactionStore $Store
    $record = Get-PcfJournalRecord $Store $Id
    if ($record.State -eq 'RolledBack') { return $record }
    Assert-PcfUndoOrder $Store $record
    $prefix = $record.Prefix
    if (-not (Test-PcfJournalMarker "$prefix.undo")) {
        Write-PcfJournalRecord $Store "$prefix.undo"
    }
    $errors = [System.Collections.Generic.List[string]]::new()
    for ($index = $record.Attempted - 1; $index -ge 0; $index--) {
        if ($record.RetiredStepIndices -contains $index) { continue }
        try {
            $outcome = Invoke-PcfJournalStep -Step $record.Steps[$index] -Undo
            if ($outcome -ceq 'Retired') { Write-PcfJournalRecord $Store "$prefix.retired.$index" }
        } catch {
            $errors.Add($_.Exception.Message)
        }
    }
    if ($errors.Count -gt 0) {
        throw ("{0} işleminin geri alınması bekliyor. {1}" -f $Id, ($errors -join ' | '))
    }
    Write-PcfJournalRecord $Store "$prefix.rolledback"
    Get-PcfJournalRecord $Store $Id
}

function Repair-PcfTransactions {
    param($Store)

    $pending = @(Get-PcfTransactions $Store | Where-Object { $_.State -eq 'Pending' } |
        Sort-Object { $_.Checkpoint.SequenceNumber } -Descending)
    $errors = [System.Collections.Generic.List[string]]::new()
    foreach ($record in $pending) {
        try {
            Undo-PcfTransaction $Store -Id $record.Id
        } catch {
            $errors.Add($_.Exception.Message)
        }
    }
    if ($errors.Count -gt 0) {
        throw ($errors -join ' | ')
    }
}

function Invoke-PcfTransaction {
    param(
        $Store,
        [Parameter(Mandatory)][ValidateLength(1, 160)][string]$Description,
        [Parameter(Mandatory)][object[]]$Steps,
        [scriptblock]$Preflight,
        [scriptblock]$Verify,
        [switch]$Trial
    )

    Assert-PcfTransactionStore $Store
    $safeSteps = @(ConvertTo-PcfSteps -Steps $Steps)
    $null = Repair-PcfTransactions $Store
    if ($null -ne $Preflight) { $null = & $Preflight }
    foreach ($step in $safeSteps) {
        Assert-PcfStepReady $step
    }
    $id = [guid]::NewGuid().ToString('D')
    $checkpoint = New-PcfRestoreCheckpoint $id
    $prefix = [System.IO.Path]::Combine($Store.Root, "txn-$id")
    $record = [pscustomobject]@{
        Version = 1
        Id = $id
        Description = $Description
        Trial = [bool]$Trial
        Checkpoint = $checkpoint
        Steps = $safeSteps
    }
    $json = Microsoft.PowerShell.Utility\ConvertTo-Json -InputObject $record -Depth 5 -Compress -ErrorAction Stop
    $stagingPath = "$prefix.staging"
    Write-PcfJournalRecord $Store $stagingPath ([System.Text.Encoding]::UTF8.GetBytes($json))
    Publish-PcfJournalIntent -Prefix $prefix
    $null = Get-PcfJournalRecord $Store $id

    try {
        for ($index = 0; $index -lt $safeSteps.Count; $index++) {
            $markAttempt = { Write-PcfJournalRecord $Store "$prefix.step.$index" }
            $null = Invoke-PcfJournalStep -Step $safeSteps[$index] -MarkAttempt $markAttempt
        }
        if ($null -ne $Verify) {
            $verified = @(& $Verify)
            if ($verified.Count -ne 1 -or $verified[0] -isnot [bool] -or -not $verified[0]) {
                throw 'İşlem sonrası doğrulama başarısız.'
            }
        }
        if (-not $Trial) {
            Write-PcfJournalRecord $Store "$prefix.commit"
        }
    } catch {
        $failure = $_.Exception.Message
        try {
            $null = Undo-PcfTransaction $Store -Id $id
        } catch {
            throw "İşlem başarısız. $failure Geri alma bekliyor. $($_.Exception.Message)"
        }
        throw "İşlem geri alındı. $failure"
    }
    if ($Trial) {
        return Undo-PcfTransaction $Store -Id $id
    }
    Get-PcfJournalRecord $Store $id
}
