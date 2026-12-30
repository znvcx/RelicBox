# Chemins portables ({Racine}/sous/dossier) et mesure des dossiers.

if (-not ('RelicBox.Disk' -as [type])) {
    # En C#, car AppData contient souvent plus de 100 000 fichiers.
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.IO;
using System.IO.Enumeration;

namespace RelicBox {
    public sealed class DirectoryStats { public long Bytes; public long Files; public long LastWriteTicks; }

    public static class Disk {
        public static DirectoryStats Measure(string path, string[] excludedDirectories) {
            var excluded = new HashSet<string>(excludedDirectories, StringComparer.OrdinalIgnoreCase);
            // Les liens et points de jonction sont ignorés : ni boucle, ni double comptage.
            var options = new EnumerationOptions {
                IgnoreInaccessible = true, RecurseSubdirectories = true, AttributesToSkip = FileAttributes.ReparsePoint
            };
            var files = new FileSystemEnumerable<(long, long)>(path,
                (ref FileSystemEntry e) => (e.Length, e.LastWriteTimeUtc.Ticks), options) {
                ShouldIncludePredicate = (ref FileSystemEntry e) => !e.IsDirectory,
                ShouldRecursePredicate = (ref FileSystemEntry e) => !excluded.Contains(e.FileName.ToString())
            };
            var stats = new DirectoryStats();
            foreach (var (length, ticks) in files) {
                stats.Bytes += length; stats.Files++;
                if (ticks > stats.LastWriteTicks) stats.LastWriteTicks = ticks;
            }
            return stats;
        }

        public static IEnumerable<string> Enumerate(string path, string[] excludedDirectories) {
            var excluded = new HashSet<string>(excludedDirectories, StringComparer.OrdinalIgnoreCase);
            var options = new EnumerationOptions {
                IgnoreInaccessible = true, RecurseSubdirectories = true, AttributesToSkip = FileAttributes.ReparsePoint
            };
            return new FileSystemEnumerable<string>(path, (ref FileSystemEntry e) => e.ToFullPath(), options) {
                ShouldIncludePredicate = (ref FileSystemEntry e) => !e.IsDirectory,
                ShouldRecursePredicate = (ref FileSystemEntry e) => !excluded.Contains(e.FileName.ToString())
            };
        }

        public static string[] List(string path, string[] excludedDirectories) {
            var list = new List<string>(Enumerate(path, excludedDirectories));
            list.Sort(StringComparer.OrdinalIgnoreCase);
            return list.ToArray();
        }
    }
}
'@
}

$exclusions = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'data/exclusions.json') -Raw | ConvertFrom-Json
$script:ExcludedDirectories = [string[]]$exclusions.directories
$script:ExcludedFiles = [string[]]$exclusions.files

function Get-RBRoots {
    <# Racines du compte courant. Bureau et Documents viennent de Windows, car OneDrive peut les déplacer. #>
    $local = [Environment]::GetFolderPath('LocalApplicationData')
    [ordered]@{
        UserProfile    = [Environment]::GetFolderPath('UserProfile')
        RoamingAppData = [Environment]::GetFolderPath('ApplicationData')
        LocalAppData   = $local
        Desktop        = [Environment]::GetFolderPath('DesktopDirectory')
        Documents      = [Environment]::GetFolderPath('MyDocuments')
        StartMenu      = [Environment]::GetFolderPath('StartMenu')
        Fonts          = Join-Path $local 'Microsoft\Windows\Fonts'
        ProgramData    = [Environment]::GetFolderPath('CommonApplicationData')
    }
}

function ConvertTo-RBPortablePath {
    <# C:\Users\alice\.gitconfig -> {UserProfile}/.gitconfig. La racine la plus précise l'emporte. #>
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][System.Collections.IDictionary]$Roots)
    $full = [IO.Path]::GetFullPath($Path).TrimEnd('\')
    $bestKey = $null
    $bestLength = -1
    $bestExact = $false
    foreach ($root in $Roots.GetEnumerator()) {
        if (-not $root.Value) { continue }
        $base = [IO.Path]::GetFullPath($root.Value).TrimEnd('\')
        if ($base.Length -le $bestLength) { continue }
        $isExact = $full -eq $base
        if ($isExact -or $full.StartsWith("$base\", [StringComparison]::OrdinalIgnoreCase)) {
            $bestKey = $root.Key
            $bestLength = $base.Length
            $bestExact = $isExact
        }
    }
    if ($null -eq $bestKey) { throw (Get-RBText 'path.outsideRoots' $Path) }
    if ($bestExact) { return "{$bestKey}" }
    "{$bestKey}/" + $full.Substring($bestLength + 1).Replace('\', '/')
}

function Resolve-RBPortablePath {
    <# Opération inverse. Refuse toute remontée hors de la racine. #>
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][System.Collections.IDictionary]$Roots)
    if ($Path -notmatch '^\{(\w+)\}(?:/(.+))?$' -or -not $Roots.Contains($Matches[1])) {
        throw (Get-RBText 'path.invalid' $Path)
    }
    $base = $Roots[$Matches[1]]
    if (-not $Matches.ContainsKey(2)) { return $base }
    $relative = $Matches[2]
    if (($relative -split '[/\\]') -contains '..' -or $relative.Contains(':')) { throw (Get-RBText 'path.invalid' $Path) }
    $resolved = Join-Path $base $relative.Replace('/', '\')
    $fullBase = [IO.Path]::GetFullPath($base).TrimEnd('\')
    $fullResolved = [IO.Path]::GetFullPath($resolved)
    if ($fullResolved -ne $fullBase -and -not $fullResolved.StartsWith("$fullBase\", [StringComparison]::OrdinalIgnoreCase)) {
        throw (Get-RBText 'path.invalid' $Path)
    }
    $resolved
}

function Measure-RBDirectory {
    <# Taille, nombre de fichiers et dernière modification, hors caches et liens. #>
    param([Parameter(Mandatory)][string]$Path)
    [RelicBox.Disk]::Measure($Path, $script:ExcludedDirectories)
}

function Write-RBTextFileAtomic {
    <# Écrit dans un fichier provisoire unique du même dossier puis le publie par renommage. #>
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Content,
        [switch]$NoOverwrite
    )
    $fullPath = [IO.Path]::GetFullPath($Path)
    $folder = Split-Path -Parent $fullPath
    if ($folder) { $null = New-Item -ItemType Directory -Path $folder -Force }
    $name = Split-Path -Leaf $fullPath
    $tmp = Join-Path $folder ".$name.$([guid]::NewGuid().ToString('N')).tmp"
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes($Content)
    try {
        $stream = [IO.FileStream]::new($tmp, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
        try {
            $stream.Write($bytes, 0, $bytes.Length)
            $stream.Flush($true)
        }
        finally { $stream.Dispose() }
        if ($NoOverwrite) {
            try {
                [IO.File]::Move($tmp, $fullPath, $false)
                return $true
            }
            catch [IO.IOException] {
                if (Test-Path -LiteralPath $fullPath) { return $false }
                throw
            }
        }
        [IO.File]::Move($tmp, $fullPath, $true)
        return $true
    }
    finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction Ignore }
    }
}
