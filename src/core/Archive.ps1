# Archive : tar.gz chiffré par age, écrit et lu en flux. Rien ne passe en clair sur le disque.

Add-Type -AssemblyName System.Formats.Tar

if (-not ('RelicBox.TarStream' -as [type])) {
    # Le lecteur de .NET refuse les attributs Windows binaires que restic joint à chaque fichier.
    # Celui-ci ne retient que le nom, la taille et la date.
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Text;

namespace RelicBox {
    /// Partie du flux qui correspond à un seul fichier. Sa taille est connue, mais il ne se lit qu'une fois.
    public sealed class TarContent : Stream {
        readonly Stream source; readonly long length; long position;
        internal TarContent(Stream source, long length) { this.source = source; this.length = length; }
        public override int Read(byte[] buffer, int offset, int count) {
            int wanted = (int)Math.Min(count, length - position);
            if (wanted <= 0) return 0;
            int read = source.Read(buffer, offset, wanted);
            if (read == 0) throw new EndOfStreamException("tar");
            position += read;
            return read;
        }
        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => length;
        public override long Position { get => position; set => throw new NotSupportedException(); }
        public override void Flush() { }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }

    public sealed class TarStream {
        readonly Stream source; long padding;
        public string Name { get; private set; }
        public TarContent Content { get; private set; }
        public DateTimeOffset Modified { get; private set; }
        public TarStream(Stream source) { this.source = source; }

        static string Text(byte[] block, int start, int length) {
            int end = Array.IndexOf(block, (byte)0, start, length);
            return Encoding.UTF8.GetString(block, start, (end < 0 ? start + length : end) - start);
        }

        static long Number(byte[] block, int start, int length) {
            if ((block[start] & 0x80) != 0) { // Grande taille, en binaire.
                long value = block[start] & 0x7F;
                for (int i = 1; i < length; i++) value = checked(value * 256 + block[start + i]);
                return value;
            }
            var text = Text(block, start, length).Trim();
            return text.Length == 0 ? 0 : Convert.ToInt64(text, 8);
        }

        byte[] ReadBytes(long size) {
            if (size > 16 * 1024 * 1024) throw new InvalidDataException("tar");
            var data = new byte[size];
            source.ReadExactly(data, 0, data.Length);
            Skip((512 - size % 512) % 512);
            return data;
        }

        void Skip(long count) {
            var buffer = new byte[512];
            while (count > 0) { int n = (int)Math.Min(count, buffer.Length); source.ReadExactly(buffer, 0, n); count -= n; }
        }

        static void Pax(byte[] data, Dictionary<string, string> values) {
            for (int i = 0; i < data.Length;) {
                int space = Array.IndexOf(data, (byte)' ', i);
                int size = space < 0 ? 0 : int.Parse(Encoding.ASCII.GetString(data, i, space - i), CultureInfo.InvariantCulture);
                int equal = space < 0 ? -1 : Array.IndexOf(data, (byte)'=', space);
                if (size <= 0 || i + size > data.Length || equal < 0 || equal >= i + size) throw new InvalidDataException("tar");
                var key = Encoding.UTF8.GetString(data, space + 1, equal - space - 1);
                if (key is "path" or "size" or "mtime") values[key] = Encoding.UTF8.GetString(data, equal + 1, i + size - 1 - equal - 1);
                i += size;
            }
        }

        /// Avance au fichier suivant. Dossiers et liens sont ignorés.
        public bool Next() {
            if (Content != null) { Content.CopyTo(Stream.Null); Skip(padding); Content = null; }
            var pax = new Dictionary<string, string>();
            string longName = null;
            var block = new byte[512];
            while (true) {
                source.ReadExactly(block, 0, 512);
                if (Array.TrueForAll(block, b => b == 0)) return false;
                long sum = 0;
                for (int i = 0; i < 512; i++) sum += i >= 148 && i < 156 ? 32 : block[i];
                if (sum != Number(block, 148, 8)) throw new InvalidDataException("tar");
                char type = (char)block[156];
                long size = Number(block, 124, 12);
                if (type == 'x') { Pax(ReadBytes(size), pax); continue; }
                if (type == 'g') { ReadBytes(size); continue; }
                if (type == 'L') { longName = Encoding.UTF8.GetString(ReadBytes(size)).TrimEnd('\0'); continue; }
                if (pax.TryGetValue("size", out var text)) size = long.Parse(text, CultureInfo.InvariantCulture);
                if (type != '0' && type != '\0') { Skip(size + (512 - size % 512) % 512); pax.Clear(); longName = null; continue; }
                var name = Text(block, 0, 100);
                var prefix = Text(block, 257, 5) == "ustar" && block[262] == 0 ? Text(block, 345, 155) : "";
                if (prefix.Length > 0) name = prefix + "/" + name;
                Name = pax.TryGetValue("path", out var path) ? path : longName ?? name;
                double seconds = pax.TryGetValue("mtime", out var time) ? double.Parse(time, CultureInfo.InvariantCulture) : Number(block, 136, 12);
                Modified = DateTimeOffset.UnixEpoch.AddSeconds(seconds);
                Content = new TarContent(source, size);
                padding = (512 - size % 512) % 512;
                return true;
            }
        }
    }
}
'@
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
        [Parameter(Mandatory)][string]$Path,
        [switch]$Replace
    )
    $null = New-Item -ItemType Directory -Path (Split-Path $Path) -Force
    if (-not $Replace -and (Test-Path -LiteralPath $Path)) { throw (Get-RBText 'archive.exists' $Path) }
    $temporary = "$Path.partiel.$([guid]::NewGuid().ToString('N'))"
    $result = [pscustomobject]@{ Path = $Path; Files = 0; Bytes = [long]0; Unreadable = @() }
    $age = Start-RBProcess age '--encrypt', '--recipient', $Recipient, '--output', $temporary
    $done = $false
    $gzip = $null
    $tar = $null
    try {
        $gzip = [IO.Compression.GZipStream]::new($age.StandardInput.BaseStream, [IO.Compression.CompressionLevel]::Optimal, $true)
        try {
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
        }
        finally {
            if ($tar) { try { $tar.Dispose() } catch { Write-Verbose "$_" } }
        }
        try { $gzip.Dispose() } catch { Write-Verbose "$_" }
        $gzip = $null
        $age.StandardInput.Close()
        $message = $age.StandardError.ReadToEnd()
        $age.WaitForExit()
        if ($age.ExitCode -ne 0) { throw (Get-RBText 'archive.ageFailed' (Protect-RBText $message.Trim())) }
        Move-Item -LiteralPath $temporary -Destination $Path -Force:$Replace
        $done = $true
    }
    finally {
        if ($gzip) { try { $gzip.Dispose() } catch { Write-Verbose "$_" } }
        if (-not $age.HasExited) { try { $age.Kill(); $age.WaitForExit() } catch { Write-Verbose "$_" } }
        $age.Dispose()
        if (-not $done -and (Test-Path -LiteralPath $temporary)) { Remove-Item -LiteralPath $temporary -ErrorAction Ignore }
    }
    $result
}

function Read-RBTar {
    <# Appelle OnEntry(nom, flux, date) pour chaque fichier. Les dossiers sont ignorés. #>
    param([Parameter(Mandatory)][IO.Stream]$Stream, [Parameter(Mandatory)][scriptblock]$OnEntry)
    $tar = [RelicBox.TarStream]::new($Stream)
    while ($tar.Next()) { & $OnEntry $tar.Name $tar.Content $tar.Modified }
}

function Read-RBSourceStream {
    <# Fichiers d'une sauvegarde ouverte, qu'elle vienne d'une archive ou d'un dépôt. #>
    param([Parameter(Mandatory)]$Archive, [string]$Identity, [Parameter(Mandatory)][scriptblock]$OnEntry)
    if ($Archive.PSObject.Properties['Repository']) {
        Read-RBSnapshotStream $Archive.Repository $Archive.Manifest.storage.filesSnapshot $Archive.Manifest.roots $OnEntry
    }
    else { Read-RBArchiveStream $Archive.Path $Identity $OnEntry }
}

function ConvertFrom-RBManifest {
    param([Parameter(Mandatory)][string]$Json, [Parameter(Mandatory)][string]$Source)
    $manifest = $Json | ConvertFrom-Json -AsHashtable -DateKind String
    if ($manifest.schemaVersion -gt 1) { throw (Get-RBText 'inventory.tooRecent' $Source) }
    $null = Test-Json -Json $Json -SchemaFile (Join-Path $script:RepoRoot 'schemas/manifest.schema.json') -ErrorAction Stop
    $manifest
}

function Read-RBArchiveStream {
    <# Lit toute l'archive et appelle OnEntry(nom, flux, date) pour chaque fichier. Échoue si elle est tronquée ou modifiée. #>
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Identity, [Parameter(Mandatory)][scriptblock]$OnEntry)
    $age = Start-RBProcess age '--decrypt', '--identity', '-', (Convert-Path -LiteralPath $Path)
    try {
        $age.StandardInput.WriteLine($Identity.Trim())
        $age.StandardInput.Close()
        $failure = $null
        try {
            $raw = $age.StandardOutput.BaseStream
            $gzip = [IO.Compression.GZipStream]::new($raw, [IO.Compression.CompressionMode]::Decompress)
            Read-RBTar $gzip $OnEntry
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
    finally {
        if (-not $age.HasExited) { try { $age.Kill() } catch { Write-Verbose "$_" } }
        $age.Dispose()
    }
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
    $manifest = ConvertFrom-RBManifest $state.Json $Path
    [pscustomobject]@{ Path = (Convert-Path -LiteralPath $Path); Manifest = $manifest; Files = $state.Files }
}
