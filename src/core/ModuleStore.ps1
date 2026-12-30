# Modules ajoutés par l'utilisateur : modèle, installation, catalogue. Copie portable de RelicBox.

$script:CatalogUrl = 'https://raw.githubusercontent.com/znvcx/RelicBox/main/catalog/catalog.json'

function Get-RBUserModulePath { Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'RelicBox\modules' }

function New-RBModuleFromTemplate {
    <# Crée un module à partir de templates/module. #>
    param([Parameter(Mandatory)][string]$Id, [Parameter(Mandatory)][string]$Name, [string]$Path = (Get-RBUserModulePath))
    if ($Id -notmatch '^[a-z0-9]+(-[a-z0-9]+)*$') { throw (Get-RBText 'module.badId' $Id) }
    $target = Join-Path $Path $Id
    if (Test-Path -LiteralPath $target) { throw (Get-RBText 'module.exists' $Id) }
    $null = New-Item -ItemType Directory -Path $target -Force
    foreach ($file in Get-ChildItem -LiteralPath (Join-Path $script:RepoRoot 'templates/module') -File) {
        $text = Get-Content -LiteralPath $file.FullName -Raw
        $json = (ConvertTo-Json $Name) -replace '^"|"$'
        $text.Replace('__ID__', $Id).Replace('__NAME__', $json) | Set-Content -LiteralPath (Join-Path $target $file.Name) -Encoding utf8NoBOM -NoNewline
    }
    $target
}

function Get-RBModulePreview {
    <# Lit un module à installer, sans l'exécuter : manifeste, code complet et empreinte, pour que l'utilisateur décide. #>
    param([Parameter(Mandatory)][string]$Path)
    $folder = Get-Item -LiteralPath $Path -ErrorAction Stop
    $json = Get-Content -LiteralPath (Join-Path $folder.FullName 'module.json') -Raw -ErrorAction Stop
    $null = Test-Json -Json $json -SchemaFile (Join-Path $script:RepoRoot 'schemas/module.schema.json') -ErrorAction Stop
    # -Force : la copie prend aussi les fichiers cachés, ils doivent être montrés et couverts par l'empreinte.
    $files = @(Get-ChildItem -LiteralPath $folder.FullName -Recurse -File -Force | Sort-Object FullName)
    $listing = $files | ForEach-Object { "$($_.FullName.Substring($folder.FullName.Length + 1)):$((Get-FileHash -LiteralPath $_.FullName).Hash)" }
    # Tout fichier installé est nommé, même quand son contenu ne peut pas être montré.
    $code = $files | ForEach-Object {
        $text = if ($_.Extension -in '.ps1', '.psm1', '.psd1', '.json', '.cmd', '.bat', '.vbs') { Get-Content -LiteralPath $_.FullName -Raw }
        else { Get-RBText 'module.notShown' $_.Length }
        "### $($_.FullName.Substring($folder.FullName.Length + 1))`n$text"
    }
    [pscustomobject]@{
        Path = $folder.FullName; Manifest = $json | ConvertFrom-Json -AsHashtable; Hash = Get-RBSha256 ($listing -join "`n")
        Code = $code -join "`n`n"
    }
}

function Install-RBModule {
    <# Installe un module après accord. Hash : empreinte montrée à l'utilisateur ; tout changement depuis est refusé. #>
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Hash, [string]$Destination = (Get-RBUserModulePath))
    $preview = Get-RBModulePreview $Path
    if ($preview.Hash -ne $Hash) { throw (Get-RBText 'module.changed') }
    $id = $preview.Manifest.id
    if (Test-Path -LiteralPath (Join-Path $script:RepoRoot "modules/$id")) { throw (Get-RBText 'module.exists' $id) }
    $null = New-Item -ItemType Directory -Path $Destination -Force
    $target = Join-Path $Destination $id
    $stamp = [guid]::NewGuid().ToString('N')
    $staging = Join-Path $Destination ".$id.$stamp.staging"
    $backup = Join-Path $Destination ".$id.$stamp.backup"
    $hadPrevious = $false
    try {
        Copy-Item -LiteralPath $preview.Path -Destination $staging -Recurse -ErrorAction Stop
        $staged = Get-RBModulePreview $staging
        if ($staged.Hash -ne $Hash) { throw (Get-RBText 'module.changed') }
        $hadPrevious = Test-Path -LiteralPath $target
        if ($hadPrevious) { Move-Item -LiteralPath $target -Destination $backup -ErrorAction Stop }
        try {
            Move-Item -LiteralPath $staging -Destination $target -ErrorAction Stop
        }
        catch {
            if ($hadPrevious -and (Test-Path -LiteralPath $backup) -and -not (Test-Path -LiteralPath $target)) {
                Move-Item -LiteralPath $backup -Destination $target -ErrorAction Ignore
            }
            throw
        }
        if ($hadPrevious -and (Test-Path -LiteralPath $backup)) {
            Remove-Item -LiteralPath $backup -Recurse -Force -ErrorAction Ignore
        }
    }
    finally {
        if (Test-Path -LiteralPath $staging) { Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction Ignore }
    }
    Write-RBLog 'module.installed' @{ id = $id; hash = $Hash }
    $id
}

function Uninstall-RBModule {
    <# Retire un module ajouté. Les modules fournis avec RelicBox ne sont pas concernés. #>
    param([Parameter(Mandatory)][string]$Id, [string]$Path = (Get-RBUserModulePath))
    if ($Id -notmatch '^[a-z0-9-]+$') { throw (Get-RBText 'module.badId' $Id) }
    $target = Join-Path $Path $Id
    if (-not (Test-Path -LiteralPath $target)) { throw (Get-RBText 'cli.unknownModule' $Id) }
    Remove-Item -LiteralPath $target -Recurse
    Write-RBLog 'module.removed' @{ id = $Id }
}

function Assert-RBHttpsUrl {
    param([string]$Url)
    $uri = $null
    if (-not ([uri]::TryCreate($Url, [UriKind]::Absolute, [ref]$uri) -and $uri.Scheme -eq 'https' -and $uri.Host)) {
        throw (Get-RBText 'module.badUrl' $Url)
    }
}

function Get-RBCatalog {
    <# Liste des modules proposés en ligne. #>
    param([string]$Url = $script:CatalogUrl)
    Assert-RBHttpsUrl $Url
    $json = (Invoke-WebRequest -Uri $Url -TimeoutSec 20).Content
    if ($json -is [byte[]]) { $json = [Text.Encoding]::UTF8.GetString($json) }
    $null = Test-Json -Json $json -SchemaFile (Join-Path $script:RepoRoot 'schemas/catalog.schema.json') -ErrorAction Stop
    ($json | ConvertFrom-Json -AsHashtable).modules
}

function Save-RBCatalogModule {
    <# Télécharge un module et contrôle son empreinte. Renvoie son dossier temporaire, à montrer puis à passer à Install-RBModule. #>
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Entry)
    Assert-RBHttpsUrl ([string]$Entry['url'])
    if ([string]$Entry['sha256'] -notmatch '^[0-9A-Fa-f]{64}$') { throw (Get-RBText 'module.badHash') }
    $folder = Join-Path ([IO.Path]::GetTempPath()) "relicbox-$([guid]::NewGuid())"
    $null = New-Item -ItemType Directory -Path $folder
    try {
        $zip = Join-Path $folder 'module.zip'
        Invoke-WebRequest -Uri $Entry.url -OutFile $zip -TimeoutSec 60
        Expand-RBCatalogModule $zip $Entry.sha256 $folder -ExpectedId ([string]$Entry['id']) -ExpectedVersion ([string]$Entry['version'])
    }
    catch {
        if (Test-Path -LiteralPath $folder) { Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction Ignore }
        throw
    }
}

function Expand-RBCatalogModule {
    param([Parameter(Mandatory)][string]$Zip, [Parameter(Mandatory)][string]$Sha256, [Parameter(Mandatory)][string]$Folder, [string]$ExpectedId, [string]$ExpectedVersion)
    if ((Get-FileHash -LiteralPath $Zip -Algorithm SHA256).Hash -ne $Sha256) { throw (Get-RBText 'module.badHash') }
    $target = Join-Path $Folder 'module'
    [IO.Compression.ZipFile]::ExtractToDirectory($Zip, $target)
    $moduleDir = if (Test-Path -LiteralPath (Join-Path $target 'module.json')) { $target } else { (Get-ChildItem -LiteralPath $target -Directory | Select-Object -First 1).FullName }
    if ($ExpectedId -or $ExpectedVersion) {
        $manifest = Get-Content -LiteralPath (Join-Path $moduleDir 'module.json') -Raw -ErrorAction Stop | ConvertFrom-Json -AsHashtable
        if ($ExpectedId -and $manifest.id -ne $ExpectedId) { throw (Get-RBText 'module.catalogIdMismatch' $ExpectedId $manifest.id) }
        if ($ExpectedVersion -and $manifest.version -ne $ExpectedVersion) { throw (Get-RBText 'module.catalogVersionMismatch' $ExpectedVersion $manifest.version) }
    }
    $moduleDir
}

function Copy-RBPortable {
    <# Copie RelicBox et ses outils dans un dossier, pour le lancer depuis un autre compte. Ne copie ni configuration ni secret. #>
    param([Parameter(Mandatory)][string]$Destination)
    $target = Join-Path $Destination 'RelicBox-application'
    $null = New-Item -ItemType Directory -Path (Join-Path $target 'bin') -Force
    foreach ($name in 'src', 'modules', 'schemas', 'templates', 'catalog', 'docs', 'relicbox.ps1', 'RelicBox.cmd', 'README.md', 'LICENSE') {
        $source = Join-Path $script:RepoRoot $name
        if (Test-Path -LiteralPath $source) { Copy-Item -LiteralPath $source -Destination $target -Recurse -Force }
    }
    foreach ($tool in 'age', 'age-keygen', 'restic', 'rclone') {
        $file = Get-Item -LiteralPath (Get-RBTool $tool)
        # winget installe parfois un lien vers l'outil : c'est le vrai fichier qu'il faut copier.
        $real = $file.ResolvedTarget ?? $file.FullName
        $copy = Join-Path $target "bin\$tool.exe"
        if ($real -ne $copy) { Copy-Item -LiteralPath $real -Destination $copy -Force }
    }
    $target
}
