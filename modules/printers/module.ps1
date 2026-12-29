function Detect {
    param($Context)
    foreach ($printer in Get-Printer | Sort-Object Name) {
        # Imprimantes virtuelles fournies par Windows.
        if ($printer.PortName -in 'PORTPROMPT:', 'SHRFAX:', 'nul:' -or $printer.DriverName -like 'Microsoft *') { continue }
        New-RBItem -Key $printer.Name -Name $printer.Name -NeedsAdmin -Details ([ordered]@{
                driver = $printer.DriverName; port = $printer.PortName; type = "$($printer.Type)" })
    }
}

function Collect {
    param($Context, $Items)
    foreach ($item in $Items) { New-RBCollected $item.Key @(New-RBDataEntry $item.Details) }
}

function Restore {
    param($Context, $Phase, $Items, $Operation)
    $installed = @(Get-Printer | ForEach-Object Name)
    foreach ($item in $Items) {
        if ($item.name -in $installed) { continue }
        $text = Get-RBLocalized @{ fr = "Ajouter l'imprimante {0} (pilote : {1})"; en = 'Add printer {0} (driver: {1})' }
        New-RBOperation manual $item ($text -f $item.name, $item.entries[0].value.driver)
    }
}

function Verify {
    param($Context, $Items)
    Restore -Context $Context -Phase Plan -Items $Items | ConvertTo-RBVerification
}
