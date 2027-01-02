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
# Pour l'expurgation seulement : la valeur entière, pas seulement son début. Un guillemet jamais refermé masque jusqu'à la fin de la ligne.
$script:SecretBlockPattern = @(
    '(?s:-----BEGIN [A-Z ]*PRIVATE KEY.*?(?:-----END [A-Z ]*PRIVATE KEY(?: BLOCK)?-----|\z))'
    '(?:_authToken|_password|password|passwd|secret|token|api_?key)["'']?\s*[=:]\s*(?:"(?:""|\\.|[^"\\\r\n])+"?|''(?:''''|\\.|[^''\\\r\n])+''?)'
    '\bnpm_[A-Za-z0-9]{20,}'
)

function Test-RBSecretName {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Name)
    $Name -match $script:SecretNamePattern
}

function Test-RBSecretText {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    ($Text -match $script:SecretTextPattern) -or ($Text -match '\bnpm_[A-Za-z0-9]{20,}')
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
    # Chaque motif lit le texte d'origine : un remplacement fait avant les autres pourrait leur cacher un secret qui le chevauche.
    $found = foreach ($pattern in @($script:SecretTextPattern) + $script:SecretBlockPattern) { [regex]::Matches($Text, $pattern, 'IgnoreCase') }
    $result = [Text.StringBuilder]::new()
    $end = 0
    foreach ($match in $found | Sort-Object Index) {
        if ($match.Index -ge $end) { $null = $result.Append($Text, $end, $match.Index - $end).Append('[masqué]') }
        $end = [Math]::Max($end, $match.Index + $match.Length)
    }
    $result.Append($Text, $end, $Text.Length - $end).ToString()
}
