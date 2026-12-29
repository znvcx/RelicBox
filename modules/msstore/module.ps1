function Detect {
    param($Context)
    # Get-StartApps donne le nom affiché ; le manifeste ne contient souvent qu'une référence de ressource.
    $names = @{}
    foreach ($app in Get-StartApps) {
        $family = ($app.AppID -split '!')[0]
        if ($app.AppID.Contains('!') -and -not $names.ContainsKey($family)) { $names[$family] = $app.Name }
    }
    $packages = Get-AppxPackage | Where-Object { "$($_.SignatureKind)" -eq 'Store' -and -not $_.IsFramework -and -not $_.NonRemovable }
    foreach ($p in $packages | Sort-Object Name) {
        # Sans entrée au menu Démarrer, c'est un composant ou une extension, pas une application.
        if (-not $names.ContainsKey($p.PackageFamilyName)) { continue }
        New-RBItem -Key $p.PackageFamilyName -Name $names[$p.PackageFamilyName] -Details ([ordered]@{
                packageFamilyName = $p.PackageFamilyName; version = "$($p.Version)" })
    }
}

function Collect {
    param($Context, $Items)
    foreach ($item in $Items) { New-RBCollected $item.Key @(New-RBDataEntry $item.Details) }
}

function Restore {
    param($Context, $Phase, $Items, $Operation)
    $installed = @(Get-AppxPackage | ForEach-Object PackageFamilyName)
    foreach ($item in $Items) {
        $family = $item.entries[0].value.packageFamilyName
        if ($family -in $installed) { continue }
        $text = Get-RBLocalized @{ fr = 'Installer depuis le Microsoft Store : {0} (ms-windows-store://pdp/?PFN={1})'; en = 'Install from the Microsoft Store: {0} (ms-windows-store://pdp/?PFN={1})' }
        New-RBOperation manual $item ($text -f $item.name, $family)
    }
}

function Verify {
    param($Context, $Items)
    Restore -Context $Context -Phase Plan -Items $Items | ConvertTo-RBVerification
}
