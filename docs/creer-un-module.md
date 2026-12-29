# Créer un module

Un module apprend à RelicBox à sauvegarder et restaurer une famille d'éléments. Le cœur n'est jamais modifié.

1. Dans **Réglages > Modules**, choisissez **Nouveau module…**, ou lancez `./relicbox.ps1 nouveau-module -Nom "Mon application"`.
2. Le module est créé dans `%LOCALAPPDATA%\RelicBox\modules\<identifiant>` et chargé au prochain passage.
3. Adaptez `module.json` (décrit par [`module.schema.json`](../schemas/module.schema.json)) et `module.ps1`.

## Les quatre fonctions

| Fonction | À renvoyer | Aides |
|---|---|---|
| `Detect` | Les éléments présents | `New-RBItem`, `New-RBClaim`, `Get-RBRegistryValues` |
| `Collect` | Les données à sauvegarder | `New-RBCollected`, `New-RBPathEntry`, `New-RBRegistryEntry`, `New-RBDataEntry` |
| `Restore` | Phase `Plan` : les opérations prévues | `Get-RBStandardOperations`, `New-RBOperation` |
| `Verify` | L'état après restauration | `ConvertTo-RBVerification` |

`$Context.Roots` donne les dossiers du compte et `$Context.Hkcu` la racine du registre. N'utilisez pas `$env:APPDATA` ni `HKCU:` directement : les tests s'exécutent sur un faux compte.

## Règles

- `Detect` et la phase `Plan` ne modifient rien.
- Marquez `-Sensitive` tout ce qui peut contenir un secret. En cas de doute, marquez.
- N'écrivez jamais une valeur secrète dans `Details` : ce champ va dans l'inventaire.
- Déclarez dans `operations` chaque type d'opération utilisé. Les autres sont refusés.
- Si le format des données change, augmentez `dataVersion`.
- Un outil externe qui échoue doit provoquer une erreur, pas une liste vide.

## Proposer un module au catalogue

Ajoutez une entrée à [`catalog/catalog.json`](../catalog/catalog.json) avec l'adresse d'un fichier zip et son empreinte SHA-256. RelicBox contrôle l'empreinte et montre le code avant toute installation.
