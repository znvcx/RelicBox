# Archive : tar.gz chiffré par age, écrit et lu en flux. Rien ne passe en clair sur le disque.

Add-Type -AssemblyName System.Formats.Tar

function Start-RBAge {
    param([Parameter(Mandatory)][string[]]$Arguments)
    $info = [Diagnostics.ProcessStartInfo]::new((Get-Command age -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source)
    foreach ($a in $Arguments) { $info.ArgumentList.Add($a) }
    $info.RedirectStandardInput = $info.RedirectStandardOutput = $info.RedirectStandardError = $true
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    [Diagnostics.Process]::Start($info)
}

function ConvertTo-RBArchiveName {
    <# {UserProfile}/a/b -> files/UserProfile/a/b #>
    param([Parameter(Mandatory)][string]$PortablePath)
    'files/' + ($PortablePath -replace '^\{(\w+)\}', '$1')
}

function Add-RBTarEntry {
    param($Writer, [string]$Name, [IO.Stream]$Content, [DateTimeOffset]$Modified = [DateTimeOffset]::UtcNow)
    $entry = [System.Formats.Tar.PaxTarEntry]::new([System.Formats.Tar.TarEntryType]::RegularFile, $Name)
    $entry.ModificationTime = $Modified
    $entry.DataStream = $Content
    $Writer.WriteEntry($entry)
}

function Write-RBArchive {
    <#
    .SYNOPSIS
    Écrit une archive chiffrée. Le fichier final n'apparaît que s'il est complet.
    .PARAMETER Files
    Table chemin portable -> chemin réel.
    .OUTPUTS
    Nombre de fichiers, octets lus, et fichiers illisibles. Le manifeste passe en « partial » s'il y en a.
    #>
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Manifest,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Files,
        [Parameter(Mandatory)][string]$Recipient,
        [Parameter(Mandatory)][string]$Path
    )
    $null = New-Item -ItemType Directory -Path (Split-Path $Path) -Force
    if (Test-Path -LiteralPath $Path) { throw (Get-RBText 'archive.exists' $Path) }
    $temporary = "$Path.partiel"
    $result = [pscustomobject]@{ Path = $Path; Files = 0; Bytes = [long]0; Unreadable = @() }
    $age = Start-RBAge '--encrypt', '--recipient', $Recipient, '--output', $temporary
    $done = $false
    try {
        $gzip = [IO.Compression.GZipStream]::new($age.StandardInput.BaseStream, [IO.Compression.CompressionLevel]::Optimal, $true)
        $tar = [System.Formats.Tar.TarWriter]::new($gzip, [System.Formats.Tar.TarEntryFormat]::Pax, $true)
        foreach ($portable in $Files.Keys) {
            $source = $null
            try {
                $info = [IO.FileInfo]::new($Files[$portable])
                if ($info.Length -le 64MB) {
                    # Copie en mémoire : le fichier peut changer de taille pendant la lecture sans abîmer l'archive.
                    $shared = [IO.FileStream]::new($info.FullName, 'Open', 'Read', 'ReadWrite, Delete')
                    try { $source = [IO.MemoryStream]::new(); $shared.CopyTo($source); $source.Position = 0 } finally { $shared.Dispose() }
                }
                else { $source = [IO.FileStream]::new($info.FullName, 'Open', 'Read', 'Read') }
            }
            catch { $result.Unreadable += $portable; if ($source) { $source.Dispose() }; continue }
            try {
                Add-RBTarEntry $tar (ConvertTo-RBArchiveName $portable) $source $info.LastWriteTimeUtc
                $result.Files++
                $result.Bytes += $source.Length
            }
            finally { $source.Dispose() }
        }
        if ($result.Unreadable) { $Manifest.status = 'partial' }
        $json = $Manifest | ConvertTo-Json -Depth 30
        $null = Test-Json -Json $json -SchemaFile (Join-Path $script:RepoRoot 'schemas/manifest.schema.json') -ErrorAction Stop
        Add-RBTarEntry $tar 'manifest.json' ([IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes($json)))
        $tar.Dispose()
        $gzip.Dispose()
        $age.StandardInput.Close()
        $message = $age.StandardError.ReadToEnd()
        $age.WaitForExit()
        if ($age.ExitCode -ne 0) { throw (Get-RBText 'archive.ageFailed' (Protect-RBText $message.Trim())) }
        Move-Item -LiteralPath $temporary -Destination $Path
        $done = $true
    }
    finally {
        if (-not $age.HasExited) { $age.Kill() ; $age.WaitForExit() }
        $age.Dispose()
        if (-not $done -and (Test-Path -LiteralPath $temporary)) { Remove-Item -LiteralPath $temporary }
    }
    $result
}

function Read-RBArchiveStream {
    <# Lit toute l'archive et appelle OnEntry(nom, flux, date) pour chaque fichier. Échoue si elle est tronquée ou modifiée. #>
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Identity, [Parameter(Mandatory)][scriptblock]$OnEntry)
    $age = Start-RBAge '--decrypt', '--identity', '-', (Convert-Path -LiteralPath $Path)
    try {
        $age.StandardInput.WriteLine($Identity.Trim())
        $age.StandardInput.Close()
        $failure = $null
        try {
            $raw = $age.StandardOutput.BaseStream
            $gzip = [IO.Compression.GZipStream]::new($raw, [IO.Compression.CompressionMode]::Decompress)
            $tar = [System.Formats.Tar.TarReader]::new($gzip)
            while ($entry = $tar.GetNextEntry()) {
                $content = $entry.DataStream ?? [IO.Stream]::Null
                & $OnEntry $entry.Name $content $entry.ModificationTime
            }
            # age n'authentifie la fin du fichier qu'une fois tout lu.
            $gzip.CopyTo([IO.Stream]::Null)
            $raw.CopyTo([IO.Stream]::Null)
        }
        catch { $failure = $_; if (-not $age.HasExited -and -not $age.WaitForExit(500)) { $age.Kill() } }
        $message = $age.StandardError.ReadToEnd()
        $age.WaitForExit()
        if ($message -match 'no identity matched|incorrect identity') { throw (Get-RBText 'archive.wrongKey') }
        if ($failure -and $age.ExitCode -le 0) { throw $failure }
        if ($age.ExitCode -ne 0) { throw (Get-RBText 'archive.damaged' (Protect-RBText $message.Trim())) }
    }
    finally { $age.Dispose() }
}

function Open-RBArchive {
    <# Vérifie toute l'archive et renvoie le manifeste et la liste des fichiers (taille, SHA-256). #>
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Identity)
    $state = @{ Json = $null; Files = @{} }
    Read-RBArchiveStream $Path $Identity {
        param($Name, $Content, $Modified)
        if ($Name -eq 'manifest.json') { $state.Json = [IO.StreamReader]::new($Content).ReadToEnd(); return }
        if ($Name -notlike 'files/*' -or $state.Files.ContainsKey($Name)) { throw (Get-RBText 'archive.unexpectedEntry' $Name) }
        $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Content))
        $state.Files[$Name] = @{ Sha256 = $hash; Length = $Content.Length }
    }
    if (-not $state.Json) { throw (Get-RBText 'archive.noManifest') }
    $manifest = $state.Json | ConvertFrom-Json -AsHashtable -DateKind String
    if ($manifest.schemaVersion -gt 1) { throw (Get-RBText 'inventory.tooRecent' $Path) }
    $null = Test-Json -Json $state.Json -SchemaFile (Join-Path $script:RepoRoot 'schemas/manifest.schema.json') -ErrorAction Stop
    [pscustomobject]@{ Path = (Convert-Path -LiteralPath $Path); Manifest = $manifest; Files = $state.Files }
}
