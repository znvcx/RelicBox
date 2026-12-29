# Textes de l'interface : un fichier par langue dans src/lang.

function Set-RBLanguage {
    param([Parameter(Mandatory)][string]$Language)
    $file = Join-Path $script:RepoRoot "src/lang/$Language.json"
    if (-not (Test-Path -LiteralPath $file)) { throw "Fichier de langue introuvable : $file" }
    $script:Language = $Language
    $script:Texts = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json -AsHashtable
}

function Get-RBText {
    <# Renvoie un texte traduit, avec substitution {0}, {1}… Une clé inconnue est renvoyée telle quelle. #>
    param([Parameter(Mandatory, Position = 0)][string]$Key, [Parameter(ValueFromRemainingArguments)][object[]]$Values)
    $text = $script:Texts[$Key]
    if (-not $text) { return $Key }
    if ($null -ne $Values) { return $text -f $Values }
    $text
}

function Get-RBLocalized {
    <# Choisit la langue courante dans un objet { fr, en }, avec repli sur le français. Accepte aussi une chaîne simple. #>
    param([Parameter(Mandatory, Position = 0)]$Value)
    if ($Value -is [string]) { return $Value }
    if ($Value -isnot [System.Collections.IDictionary]) {
        $table = @{}
        foreach ($p in $Value.PSObject.Properties) { $table[$p.Name] = $p.Value }
        $Value = $table
    }
    if ($Value[$script:Language]) { $Value[$script:Language] } else { $Value['fr'] }
}
