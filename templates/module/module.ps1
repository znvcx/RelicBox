# Module « __ID__ ». Documentation : docs/creer-un-module.md

function Detect {
    # Lecture seule. Renvoie un New-RBItem par élément trouvé.
    param($Context)
    $path = Join-Path $Context.Roots.RoamingAppData 'MonApplication\config.json'
    if (Test-Path -LiteralPath $path) {
        New-RBItem -Key 'config' -Name (Get-RBLocalized @{ fr = 'Configuration'; en = 'Configuration' }) -Path $path
    }
}

function Collect {
    # Décrit ce qu'il faut sauvegarder pour les éléments cochés. RelicBox copie lui-même les fichiers.
    param($Context, $Items)
    foreach ($item in $Items) { New-RBCollected $item.Key @(New-RBPathEntry $Context $item.Path) }
}

function Restore {
    # Phase Plan : renvoie les opérations prévues, sans rien modifier.
    # Phase Apply : exécute une opération « module.action » de ce module.
    param($Context, $Phase, $Items, $Operation)
    foreach ($item in $Items) { Get-RBStandardOperations $Context $item }
}

function Verify {
    # Un élément est en place quand son plan n'a plus rien à faire.
    param($Context, $Items)
    Restore -Context $Context -Phase Plan -Items $Items | ConvertTo-RBVerification
}
