# Dépôt restic : dossier local, réseau, clé USB, ou Google Drive par rclone.

$script:DriveLocation = 'rclone:relicbox-drive:RelicBox'

function Get-RBCredentialName { param([Parameter(Mandatory)][string]$Location) 'RelicBox:' + (Get-RBSha256 $Location.ToLowerInvariant()).Substring(7, 24) }

function New-RBRepository {
    <# Décrit un dépôt. Password : mot de passe principal, clé de récupération, ou vide pour lire le Gestionnaire d'identifiants. #>
    param([Parameter(Mandatory)][string]$Location, [Parameter(Mandatory)][string]$DataPath, [string]$Password)
    [pscustomobject]@{
        PSTypeName = 'RelicBox.Repository'; Location = $Location; DataPath = $DataPath
        Password   = if ($Password) { $Password } else { [RelicBox.Credentials]::Read((Get-RBCredentialName $Location)) }
    }
}

function Get-RBResticEnvironment {
    param([Parameter(Mandatory)]$Repository, [string]$Password = $Repository.Password)
    if (-not $Password) { throw (Get-RBText 'repo.noPassword') }
    $environment = @{ RESTIC_REPOSITORY = $Repository.Location; RESTIC_PASSWORD = $Password }
    if ($Repository.Location -like 'rclone:*') { $environment += Get-RBRcloneEnvironment $Repository.DataPath }
    $environment
}

function Invoke-RBRestic {
    param([Parameter(Mandatory)]$Repository, [Parameter(Mandatory)][string[]]$Arguments, [string]$InputText, [string]$Password, [int[]]$Accept = @(0))
    $environment = if ($Password) { Get-RBResticEnvironment $Repository $Password } else { Get-RBResticEnvironment $Repository }
    $result = Invoke-RBTool restic $Arguments $environment $InputText
    if ($result.ExitCode -eq 12) { throw (Get-RBText 'archive.wrongKey') }
    if ($result.ExitCode -notin $Accept) {
        $message = Protect-RBText (($result.Error.Trim() -split "`n" | Select-Object -Last 3) -join ' ')
        if ($result.ExitCode -eq 11) { $message = Get-RBText 'repo.locked' }
        throw (Get-RBText 'repo.failed' $message)
    }
    $result
}

# --- Google Drive ---------------------------------------------------------

function Get-RBRcloneEnvironment {
    <# RelicBox a sa propre configuration rclone, chiffrée : elle contient le jeton Google. #>
    param([Parameter(Mandatory)][string]$DataPath)
    $password = [RelicBox.Credentials]::Read('RelicBox:rclone')
    if (-not $password) { throw (Get-RBText 'drive.notConnected') }
    @{ RCLONE_CONFIG = Join-Path $DataPath 'rclone.conf'; RCLONE_CONFIG_PASS = $password }
}

function Connect-RBDrive {
    <#
    .SYNOPSIS
    Ouvre le navigateur pour que l'utilisateur autorise l'accès à Google Drive, limité aux fichiers créés par RelicBox.
    .DESCRIPTION
    La configuration est chiffrée avant que le jeton n'y soit écrit.
    #>
    param([Parameter(Mandatory)][string]$DataPath)
    $null = New-Item -ItemType Directory -Path $DataPath -Force
    $file = Join-Path $DataPath 'rclone.conf'
    $temp = "$file.new.$([guid]::NewGuid().ToString('N'))"
    $backup = "$file.bak.$([guid]::NewGuid().ToString('N'))"
    $previousPassword = [RelicBox.Credentials]::Read('RelicBox:rclone')
    $hadConfig = Test-Path -LiteralPath $file
    $password = [Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes(32))
    $setup = @{ RCLONE_CONFIG = $temp; RELICBOX_RCLONE = $password }
    $tempEnv = @{ RCLONE_CONFIG = $temp; RCLONE_CONFIG_PASS = $password }
    $replaced = $false
    $credUpdated = $false
    $done = $false
    try {
        $touch = Invoke-RBTool rclone 'config', 'touch' $setup
        if ($touch.ExitCode -ne 0) { throw (Get-RBText 'drive.encryptionFailed') }
        $result = Invoke-RBTool rclone 'config', 'encryption', 'set', '--password-command', 'cmd /c echo %RELICBOX_RCLONE%' $setup
        if ($result.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $temp) -or (Get-Content -LiteralPath $temp -Raw) -notmatch 'RCLONE_ENCRYPT') {
            throw (Get-RBText 'drive.encryptionFailed')
        }
        $result = Invoke-RBTool rclone 'config', 'create', 'relicbox-drive', 'drive', 'scope=drive.file' $tempEnv -TimeoutSeconds 180
        if ($result.ExitCode -eq 0) { $result = Invoke-RBTool rclone 'lsd', 'relicbox-drive:', '--max-depth', '1' $tempEnv }
        if ($result.ExitCode -ne 0) { throw (Get-RBText 'drive.failed' (Protect-RBText (($result.Error.Trim() -split "`n")[-1]))) }
        if ($hadConfig) { Move-Item -LiteralPath $file -Destination $backup -Force -ErrorAction Stop }
        Move-Item -LiteralPath $temp -Destination $file -Force -ErrorAction Stop
        $replaced = $true
        [RelicBox.Credentials]::Write('RelicBox:rclone', $password)
        $credUpdated = $true
        $done = $true
        $script:DriveLocation
    }
    finally {
        if (-not $done) {
            if ($credUpdated) {
                if ($previousPassword) { [RelicBox.Credentials]::Write('RelicBox:rclone', $previousPassword) }
                else { [RelicBox.Credentials]::Delete('RelicBox:rclone') }
            }
            # L'ancienne configuration peut avoir été écartée sans que la nouvelle soit en place.
            if (Test-Path -LiteralPath $backup) { Move-Item -LiteralPath $backup -Destination $file -Force -ErrorAction Ignore }
            elseif ($replaced -and (Test-Path -LiteralPath $file)) { Remove-Item -LiteralPath $file -ErrorAction Ignore }
            if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -ErrorAction Ignore }
        }
        # Après un échec, une copie qui n'a pas pu être remise en place est conservée.
        elseif (Test-Path -LiteralPath $backup) { Remove-Item -LiteralPath $backup -ErrorAction Ignore }
    }
}

# --- Disques --------------------------------------------------------------

function Get-RBLocalDrive {
    <# Disques locaux prêts, sans le lecteur virtuel de Google Drive. #>
    [IO.DriveInfo]::GetDrives() | Where-Object { $_.DriveType -in 'Fixed', 'Removable' -and $_.IsReady -and $_.VolumeLabel -notlike 'Google Drive*' }
}

function Get-RBPlace {
    <#
    .SYNOPSIS
    Endroits où sauvegarder, du plus sûr au moins sûr. Lecture seule.
    .OUTPUTS
    Kind : removable, otherDisk, sameDisk, system, ou unknown si Windows ne dit pas de quel disque il s'agit.
    #>
    param([long]$MinimumFree = 2GB)
    $system = [Environment]::GetEnvironmentVariable('SystemDrive')
    $disks = @{}
    try { foreach ($p in Get-Partition -ErrorAction Stop) { if ($p.DriveLetter -match '[A-Z]') { $disks["$($p.DriveLetter):"] = $p.DiskNumber } } } catch { $disks = @{} }
    $order = 'removable', 'otherDisk', 'unknown', 'sameDisk', 'system'
    @(foreach ($d in Get-RBLocalDrive) {
            if ($d.AvailableFreeSpace -lt $MinimumFree) { continue }
            $name = $d.Name.TrimEnd('\')
            $kind = if ($name -eq $system) { 'system' }
            elseif ("$($d.DriveType)" -eq 'Removable') { 'removable' }
            elseif (-not $disks.ContainsKey($name) -or -not $disks.ContainsKey($system)) { 'unknown' }
            elseif ($disks[$name] -eq $disks[$system]) { 'sameDisk' }
            else { 'otherDisk' }
            # Sur le disque de Windows, un dossier hors du profil reste lisible depuis un autre compte.
            [pscustomobject]@{ Drive = $name; Label = $d.VolumeLabel; Free = $d.AvailableFreeSpace; Kind = $kind; Path = [IO.Path]::Combine($d.Name, $(if ($kind -eq 'system') { 'Sauvegardes' } else { 'RelicBox' })) }
        }) | Sort-Object { $order.IndexOf($_.Kind) }, { -$_.Free }
}

function Find-RBBackupFolder {
    <# Dossiers qui contiennent déjà un dépôt RelicBox : ceux indiqués, puis les emplacements habituels de chaque disque. #>
    param([string[]]$Folder = @(), [string[]]$Drive = @(Get-RBLocalDrive | ForEach-Object Name))
    # Join-Path échoue sur un disque que PowerShell ne connaît pas encore, comme une clé USB tout juste branchée.
    $candidates = @($Folder) + @(foreach ($d in $Drive) { $d; [IO.Path]::Combine($d, 'RelicBox'); [IO.Path]::Combine($d, 'Sauvegardes') })
    $candidates | Where-Object { $_ -and [IO.File]::Exists([IO.Path]::Combine($_, 'RelicBox-depot', 'config')) } | Select-Object -Unique
}

# --- Connexion ------------------------------------------------------------

function Resolve-RBLocation {
    <# Dossier choisi -> emplacement du dépôt. Accepte le dossier du dépôt lui-même ou son parent. #>
    param([Parameter(Mandatory)][string]$Path)
    if ($Path -like 'rclone:*') { return $Path }
    if (-not [IO.Path]::IsPathFullyQualified($Path)) { throw (Get-RBText 'path.invalid' $Path) }
    if (Test-Path -LiteralPath (Join-Path $Path 'config') -PathType Leaf) { return $Path.TrimEnd('\') }
    Join-Path $Path 'RelicBox-depot'
}

function Connect-RBRepository {
    <#
    .SYNOPSIS
    Crée le dépôt, ou s'y rattache avec la clé de récupération.
    .DESCRIPTION
    Chaque compte Windows reçoit son propre mot de passe aléatoire, gardé dans le Gestionnaire d'identifiants.
    La clé de récupération ouvre toujours le dépôt et n'est enregistrée nulle part.
    #>
    param([Parameter(Mandatory)][string]$Location, [Parameter(Mandatory)][string]$Identity, [Parameter(Mandatory)][string]$DataPath)
    $Identity = $Identity.Trim()
    $null = Get-RBRecipient $Identity
    $repository = New-RBRepository $Location $DataPath -Password $Identity
    $name = Get-RBCredentialName $Location
    if ($Location -notlike 'rclone:*') { $null = New-Item -ItemType Directory -Path $Location -Force -ErrorAction Stop }
    $probe = Invoke-RBRestic $repository 'cat', 'config', '--no-lock' -Accept 0, 10
    if ($probe.ExitCode -eq 0) {
        $stored = [RelicBox.Credentials]::Read($name)
        if ($stored) {
            try { $null = Invoke-RBRestic $repository 'cat', 'config', '--no-lock' -Password $stored; $repository.Password = $stored; return $repository }
            catch {
                if ($_.Exception.Message -ne (Get-RBText 'archive.wrongKey')) { throw }
                Write-Verbose 'Mot de passe enregistré périmé : un nouveau est créé.'
            }
        }
        $password = New-RBPassword
        $null = Invoke-RBRestic $repository 'key', 'add' -InputText "$password`n"
    }
    else {
        $password = New-RBPassword
        $null = Invoke-RBRestic $repository @('init') -Password $password
        $null = Invoke-RBRestic $repository 'key', 'add' -Password $password -InputText "$Identity`n"
        # Preuve que la clé de récupération ouvre bien le dépôt, avant d'y confier quoi que ce soit.
        $null = Invoke-RBRestic $repository 'cat', 'config', '--no-lock'
    }
    [RelicBox.Credentials]::Write($name, $password)
    $repository.Password = $password
    $repository
}

# --- Instantanés ----------------------------------------------------------

function Write-RBSnapshot {
    <# Sauvegarde incrémentielle : un instantané pour les fichiers, puis un pour le manifeste, qui valide l'ensemble. #>
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Manifest, [Parameter(Mandatory)][System.Collections.IDictionary]$Files, [Parameter(Mandatory)]$Repository)
    $result = [pscustomobject]@{ Path = $Repository.Location; Files = 0; Bytes = [long]0; Added = [long]0; Unreadable = @() }
    $time = [DateTime]::Now.ToString('yyyy-MM-dd HH:mm:ss', [cultureinfo]::InvariantCulture)
    $common = '--json', '--host', $Manifest.machine.name, '--time', $time, '--group-by', 'host,tags', '--tag'
    $tags = "relicbox,profile:$($Manifest.profileId)"
    $snapshot = $null
    if ($Files.Count) {
        $list = (@($Files.Values | ForEach-Object { [IO.Path]::GetFullPath($_) }) -join "`0") + "`0"
        $run = Invoke-RBRestic $Repository (@('backup', '--files-from-raw', '-') + $common + "$tags,kind:files") -InputText $list -Accept 0, 3
        $summary = $run.Output -split "`n" | Where-Object { $_ -like '*"message_type":"summary"*' } | Select-Object -Last 1 | ConvertFrom-Json
        $snapshot = $summary.snapshot_id
        $result.Files = $summary.total_files_processed
        $result.Bytes = $summary.total_bytes_processed
        $result.Added = $summary.data_added_packed
        if ($run.ExitCode -eq 3) {
            $Manifest.status = 'partial'
            $result.Unreadable = @($run.Error -split "`n" | Where-Object { $_ -like '{*"error"*' } | ForEach-Object { try { ($_ | ConvertFrom-Json).item } catch { } } | Where-Object { $_ } | Select-Object -Unique)
        }
    }
    $Manifest.storage = [ordered]@{ engine = 'restic'; filesSnapshot = $snapshot }
    $json = $Manifest | ConvertTo-Json -Depth 30
    $null = Test-Json -Json $json -SchemaFile (Join-Path $script:RepoRoot 'schemas/manifest.schema.json') -ErrorAction Stop
    $manifestTags = "$tags,kind:manifest,status:$($Manifest.status)" + $(if ($snapshot) { ",files:$snapshot" })
    $null = Invoke-RBRestic $Repository (@('backup', '--stdin', '--stdin-filename', '/manifest.json') + $common + $manifestTags) -InputText $json
    $result
}

function Get-RBSnapshot {
    <# Sauvegardes complètes du dépôt, la plus récente d'abord. #>
    param([Parameter(Mandatory)]$Repository, [string]$ProfileId)
    $filter = 'relicbox,kind:manifest' + $(if ($ProfileId) { ",profile:$ProfileId" })
    $run = Invoke-RBRestic $Repository 'snapshots', '--json', '--no-lock', '--tag', $filter
    @($run.Output | ConvertFrom-Json) | Where-Object { $_ } | ForEach-Object {
        [pscustomobject]@{
            PSTypeName = 'RelicBox.Snapshot'; Id = $_.id; Time = ([datetime]$_.time).ToLocalTime(); Machine = $_.hostname
            User = ("$($_.PSObject.Properties['username']?.Value)" -split '\\')[-1]
            Files = @($_.tags | Where-Object { $_ -like 'files:*' } | ForEach-Object { $_.Substring(6) }) | Select-Object -First 1
            Status = @($_.tags | Where-Object { $_ -like 'status:*' } | ForEach-Object { $_.Substring(7) }) | Select-Object -First 1
        }
    } | Sort-Object Time -Descending
}

function Read-RBSnapshotStream {
    <# Fichiers d'un instantané, en flux, avec les mêmes noms que dans une archive. #>
    param([Parameter(Mandatory)]$Repository, [Parameter(Mandatory)][string]$Snapshot, [Parameter(Mandatory)][System.Collections.IDictionary]$Roots, [Parameter(Mandatory)][scriptblock]$OnEntry)
    # Autre nom qu'OnEntry : dans le bloc ci-dessous, OnEntry désignerait le paramètre de Read-RBTar.
    $forward = $OnEntry
    $process = Start-RBProcess restic 'dump', '--no-lock', '--archive', 'tar', $Snapshot, '/' (Get-RBResticEnvironment $Repository)
    try {
        $process.StandardInput.Close()
        $errors = $process.StandardError.ReadToEndAsync()
        $failure = $null
        try {
            Read-RBTar $process.StandardOutput.BaseStream {
                param($Name, $Content, $Modified)
                # restic note « C:\Users » sous la forme « C/Users ».
                $path = $Name -replace '^/?([A-Za-z])/', '$1:\' -replace '/', '\'
                & $forward (ConvertTo-RBArchiveName (ConvertTo-RBPortablePath $path $Roots)) $Content $Modified
            }
            $process.StandardOutput.BaseStream.CopyTo([IO.Stream]::Null)
        }
        catch { $failure = $_; if (-not $process.HasExited -and -not $process.WaitForExit(500)) { $process.Kill() } }
        $process.WaitForExit()
        if ($failure -and $process.ExitCode -le 0) { throw $failure }
        if ($process.ExitCode -ne 0) { throw (Get-RBText 'repo.failed' (Protect-RBText $errors.GetAwaiter().GetResult().Trim())) }
    }
    finally {
        if (-not $process.HasExited) { try { $process.Kill() } catch { Write-Verbose "$_" } }
        $process.Dispose()
    }
}

function Open-RBSnapshot {
    <# Équivalent d'Open-RBArchive pour une sauvegarde du dépôt. #>
    param([Parameter(Mandatory)]$Repository, [Parameter(Mandatory)][string]$Id)
    $json = (Invoke-RBRestic $Repository 'dump', '--no-lock', $Id, '/manifest.json').Output
    $manifest = ConvertFrom-RBManifest $json $Id
    $files = @{}
    if ($manifest.storage.filesSnapshot) {
        Read-RBSnapshotStream $Repository $manifest.storage.filesSnapshot $manifest.roots {
            param($Name, $Content, $Modified)
            $files[$Name] = @{ Sha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Content)); Length = $Content.Length }
        }
    }
    [pscustomobject]@{ Path = "$($Repository.Location) ($($Id.Substring(0, 8)))"; Manifest = $manifest; Files = $files; Repository = $Repository }
}

# --- Entretien ------------------------------------------------------------

function Invoke-RBMaintenance {
    <#
    .SYNOPSIS
    Applique la rétention au profil courant, puis, une fois par semaine, libère la place et contrôle le dépôt.
    .DESCRIPTION
    La règle porte sur les manifestes. Un instantané de fichiers qu'aucun manifeste conservé ne cite est ensuite supprimé.
    #>
    param([Parameter(Mandatory)]$Repository, [Parameter(Mandatory)][string]$ProfileId, [Parameter(Mandatory)][hashtable]$Retention, [switch]$Full)
    $null = Invoke-RBRestic $Repository 'forget', '--tag', "relicbox,kind:manifest,profile:$ProfileId", '--group-by', 'host',
        '--keep-daily', "$($Retention.daily)", '--keep-weekly', "$($Retention.weekly)", '--keep-monthly', "$($Retention.monthly)"
    $kept = @(Get-RBSnapshot $Repository $ProfileId)
    # Sans manifeste conservé, on ne sait pas ce qui est utile : ne rien supprimer.
    if ($kept) {
        $run = Invoke-RBRestic $Repository 'snapshots', '--json', '--no-lock', '--tag', "relicbox,kind:files,profile:$ProfileId"
        $orphans = @(@($run.Output | ConvertFrom-Json) | Where-Object { $_ -and $_.id -notin $kept.Files } | ForEach-Object { $_.id })
        if ($orphans) { $null = Invoke-RBRestic $Repository (@('forget') + $orphans) }
    }
    if ($Full) {
        $null = Invoke-RBRestic $Repository @('prune')
        $null = Invoke-RBRestic $Repository @('check')
    }
}
