# Préparation commune aux tests du dépôt restic : faux compte « alice », dépôt et première sauvegarde.
$repo = Split-Path (Split-Path $PSScriptRoot)
Import-Module (Join-Path $repo 'src/core/RelicBox.psd1') -Force -Global
$modules = @(Get-RBModule -Path (Join-Path $repo 'modules') | Where-Object Id -In 'dotfiles', 'environment', 'appdata')
function New-Account([string]$Name) {
    $u = "$TestDrive\$Name"
    $roots = [ordered]@{ UserProfile = $u; RoamingAppData = "$u\AppData\Roaming"; LocalAppData = "$u\AppData\Local"; Documents = "$u\Documents" }
    foreach ($r in $roots.Values) { $null = New-Item -ItemType Directory $r -Force }
    $null = New-Item "TestRegistry:\$Name\Environment" -Force
    New-RBContext -Roots $roots -Hkcu "TestRegistry:\$Name"
}
function Set-File($Context, [string]$Path, [string]$Content) { $null = New-Item -ItemType File (Join-Path $Context.Roots.UserProfile $Path) -Value $Content -Force }
function Get-Data([string]$Name) { "$TestDrive\data-$Name" }

$a = New-Account 'alice'
Set-File $a '.gitconfig' 'version 1'
Set-File $a 'AppData\Roaming\vlc\été [1].txt' 'accents'
Set-File $a 'AppData\Roaming\vlc\vide' ''
Set-File $a 'AppData\Roaming\vlc\gros' ('x' * 200000)
$null = New-ItemProperty 'TestRegistry:\alice\Environment' -Name 'EDITOR' -Value 'code'
$key = New-RBRecoveryKey
$location = Resolve-RBLocation "$TestDrive\disque"
$depot = Connect-RBRepository $location $key (Get-Data 'alice')
Save-RBConfig (Get-Data 'alice') @{ recipient = Get-RBRecipient $key; destination = $location; include = @(); exclude = @() }
$first = Invoke-RBRepositoryBackup -DataPath (Get-Data 'alice') -Context $a -Module $modules
$snapshots = @(Get-RBSnapshot $depot)
