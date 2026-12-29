# Outils externes (age, restic, rclone) et Gestionnaire d'identifiants Windows.

$script:ToolCache = @{}

function Update-RBPath {
    <# Reprend le PATH actuel de Windows : un outil installé après le démarrage du processus n'y est pas encore. bin/ sert à la copie portable. #>
    $parts = @(
        $env:Path -split ';'
        [Environment]::GetEnvironmentVariable('Path', 'Machine') -split ';'
        [Environment]::GetEnvironmentVariable('Path', 'User') -split ';'
        Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Microsoft\WinGet\Links'
        Join-Path $script:RepoRoot 'bin'
    )
    $env:Path = ($parts | Where-Object { $_ } | Select-Object -Unique) -join ';'
    $script:ToolCache.Clear()
}

function Get-RBTool {
    param([Parameter(Mandatory)][string]$Name)
    if ($script:ToolCache.ContainsKey($Name) -and (Test-Path -LiteralPath $script:ToolCache[$Name] -PathType Leaf)) {
        return $script:ToolCache[$Name]
    }
    $command = Get-Command $Name -CommandType Application -ErrorAction Ignore | Select-Object -First 1
    if ($command) { $script:ToolCache[$Name] = $command.Source; return $command.Source }
    # Sans droit de créer un lien, winget garde le nom d'origine : restic_0.20.0_windows_amd64.exe.
    $packages = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Microsoft\WinGet\Packages'
    $file = Get-ChildItem -Path $packages -Filter "$Name*" -Directory -ErrorAction Ignore | Get-ChildItem -Recurse -File -Filter '*.exe' |
        Where-Object Name -Match "^$([regex]::Escape($Name))(_.*)?\.exe$" | Sort-Object LastWriteTime | Select-Object -Last 1
    if (-not $file) { throw (Get-RBText 'tool.missing' $Name) }
    $script:ToolCache[$Name] = $file.FullName
    $file.FullName
}

if (-not ('RelicBox.Credentials' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;

namespace RelicBox {
    public static class Credentials {
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct Native {
            public uint Flags; public uint Type; public string TargetName; public string Comment; public long LastWritten;
            public uint BlobSize; public IntPtr Blob; public uint Persist; public uint AttributeCount; public IntPtr Attributes;
            public string TargetAlias; public string UserName;
        }
        [DllImport("advapi32.dll", EntryPoint = "CredWriteW", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool CredWrite(ref Native credential, uint flags);
        [DllImport("advapi32.dll", EntryPoint = "CredReadW", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool CredRead(string target, uint type, uint flags, out IntPtr credential);
        [DllImport("advapi32.dll", EntryPoint = "CredDeleteW", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool CredDelete(string target, uint type, uint flags);
        [DllImport("advapi32.dll")] static extern void CredFree(IntPtr buffer);

        public static void Write(string target, string secret) {
            var bytes = Encoding.Unicode.GetBytes(secret);
            var blob = Marshal.AllocHGlobal(bytes.Length);
            try {
                Marshal.Copy(bytes, 0, blob, bytes.Length);
                // Type 1 : générique. Persist 2 : ce PC seulement, sans itinérance.
                var c = new Native { Type = 1, TargetName = target, UserName = "RelicBox", Blob = blob, BlobSize = (uint)bytes.Length, Persist = 2 };
                if (!CredWrite(ref c, 0)) throw new Win32Exception();
            } finally { Marshal.FreeHGlobal(blob); }
        }

        public static string Read(string target) {
            if (!CredRead(target, 1, 0, out var pointer)) return null;
            try {
                var c = Marshal.PtrToStructure<Native>(pointer);
                return Marshal.PtrToStringUni(c.Blob, (int)c.BlobSize / 2);
            } finally { CredFree(pointer); }
        }

        public static void Delete(string target) { CredDelete(target, 1, 0); }
    }
}
'@
}

function New-RBPassword { [Convert]::ToBase64String([Security.Cryptography.RandomNumberGenerator]::GetBytes(32)) }

function Start-RBProcess {
    <# Lance un outil avec ses entrées et sorties redirigées. Les secrets passent par Environment, jamais par la ligne de commande. #>
    param([Parameter(Mandatory)][string]$Tool, [string[]]$Arguments = @(), [hashtable]$Environment = @{})
    $info = [Diagnostics.ProcessStartInfo]::new((Get-RBTool $Tool))
    foreach ($a in $Arguments) { $info.ArgumentList.Add($a) }
    foreach ($name in $Environment.Keys) { $info.Environment[$name] = $Environment[$name] }
    $info.RedirectStandardInput = $info.RedirectStandardOutput = $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = $info.StandardErrorEncoding = [Text.UTF8Encoding]::new($false)
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    [Diagnostics.Process]::Start($info)
}

function Invoke-RBTool {
    <# Exécute un outil jusqu'au bout (ou jusqu'à TimeoutSeconds). Renvoie ExitCode, Output et Error. #>
    param([Parameter(Mandatory)][string]$Tool, [string[]]$Arguments = @(), [hashtable]$Environment = @{}, [string]$InputText, [int]$TimeoutSeconds = 0)
    $process = Start-RBProcess $Tool $Arguments $Environment
    try {
        $output = $process.StandardOutput.ReadToEndAsync()
        $errors = $process.StandardError.ReadToEndAsync()
        try {
            if ($InputText) {
                $bytes = [Text.UTF8Encoding]::new($false).GetBytes($InputText)
                $process.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
            }
            $process.StandardInput.Close()
        }
        catch [IO.IOException] { Write-Verbose 'Processus terminé avant la fin de son entrée.' }
        if ($TimeoutSeconds -gt 0) {
            if (-not $process.WaitForExit($TimeoutSeconds * 1000)) {
                throw (Get-RBText 'tool.timeout' $Tool $TimeoutSeconds)
            }
        }
        else {
            $process.WaitForExit()
        }
        [pscustomobject]@{ ExitCode = $process.ExitCode; Output = $output.GetAwaiter().GetResult(); Error = $errors.GetAwaiter().GetResult() }
    }
    finally {
        if (-not $process.HasExited) { try { $process.Kill() } catch { Write-Verbose "$_" } }
        $process.Dispose()
    }
}
