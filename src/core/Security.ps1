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

function Protect-RBText {
    <# Remplace les secrets reconnaissables avant tout affichage ou enregistrement. #>
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    $Text -replace $script:SecretTextPattern, '[masqué]'
}
