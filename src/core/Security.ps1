# Repérage des secrets et expurgation des messages.

$script:SecretNamePattern = '(?i)(pass(word|wd|phrase)?|secret|token|credential|api_?key|access_?key|private_?key|(^|_)(key|pat|pwd|auth)$|connection_?string|_dsn$)'
$script:SecretTextPattern = @(
    '-----BEGIN [A-Z ]*PRIVATE KEY'
    'AGE-SECRET-KEY-(PQ-)?1[0-9A-Z]+'
    '\bgh[pousr]_[A-Za-z0-9]{20,}'
    '\bgithub_pat_\w{20,}'
    '\bglpat-[\w-]{15,}'
    '\bsk-[\w-]{20,}'
    '\bxox[abprs]-[\w-]{10,}'
    '\bA(KIA|SIA)[0-9A-Z]{16}\b'
    '\bAIza[\w-]{30,}'
    '\beyJ[\w-]{10,}\.[\w-]{10,}\.[\w-]*'
    '://[^/\s:@]*:[^@\s/]+@'
    '(?im)(_authToken|_password|password|passwd|secret|token|api_?key)["'']?\s*[=:]\s*["'']?[^\s"'']{6,}'
) -join '|'

function Test-RBSecretName {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Name)
    $Name -match $script:SecretNamePattern
}

function Test-RBSecretText {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    $Text -match $script:SecretTextPattern
}

function Test-RBSecretFolder {
    <# Vrai si un fichier du dossier porte un nom de secret, ou si un petit fichier de réglages en contient un. #>
    param([Parameter(Mandatory)][string]$Path)
    foreach ($file in [RelicBox.Disk]::Enumerate($Path, $script:ExcludedDirectories)) {
        $info = [IO.FileInfo]::new([IO.Path]::Combine($Path, $file))
        if ($info.Extension -notin '.json', '.ini', '.toml', '.yaml', '.yml', '.conf', '.cfg', '.config', '.env', '.xml', '.txt', '.key', '.pem', '') { continue }
        if (Test-RBSecretName $info.BaseName) { return $true }
        if (-not $info.Exists -or $info.Length -gt 1MB) { continue }
        try {
            $reader = [IO.StreamReader]::new([IO.FileStream]::new($info.FullName, 'Open', 'Read', 'ReadWrite, Delete'))
            try { if (Test-RBSecretText $reader.ReadToEnd()) { return $true } } finally { $reader.Dispose() }
        }
        catch { continue }
    }
    $false
}

function Protect-RBText {
    <# Remplace les secrets reconnaissables avant tout affichage ou enregistrement. #>
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    $Text -replace $script:SecretTextPattern, '[masqué]'
}
