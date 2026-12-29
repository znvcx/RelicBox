# RelicBox

Outil de sauvegarde et de restauration de la configuration d'un PC Windows 11 : logiciels, réglages et fichiers de configuration. On coche ce qu'on veut garder, l'outil le sauvegarde chiffré, puis le remet en place sur un nouveau PC ou un nouveau compte Windows.

> **État : en développement.** L'outil sait inventorier un PC, le sauvegarder dans une archive chiffrée et la restaurer, en ligne de commande. Il n'a pas encore été essayé sur un vrai compte neuf : gardez une autre sauvegarde.

- [Cahier des charges](docs/cahier-des-charges.md)
- [Spécification](docs/specification.md)
- [Schémas JSON](schemas) et [exemples](examples)

## Utilisation

Il faut Windows 11 et PowerShell 7.5 ou plus récent (`winget install Microsoft.PowerShell`), et age pour les sauvegardes (`winget install FiloSottile.age`). Aucun droit administrateur n'est nécessaire.

```powershell
./relicbox.ps1 analyser            # inventorie le compte et enregistre un fichier JSON
./relicbox.ps1 analyser -Detail    # affiche aussi chaque élément
./relicbox.ps1 comparer            # montre ce qui a changé entre les deux derniers inventaires
./relicbox.ps1 modules             # liste les modules
```

L'analyse ne modifie aucun réglage. Les inventaires sont enregistrés dans `%LOCALAPPDATA%\RelicBox\inventories`. Ils ne contiennent aucun mot de passe, mais décrivent votre PC : ne les publiez pas.

### Sauvegarder et restaurer

```powershell
./relicbox.ps1 cle                                      # une seule fois : crée la clé de récupération
./relicbox.ps1 choisir -Inclure 'dotfiles:.ssh/*'       # ajoute des éléments décochés, comme les clés SSH
./relicbox.ps1 sauvegarder -Sortie E:\Sauvegardes
./relicbox.ps1 verifier -Archive E:\Sauvegardes\….relicbox.age
./relicbox.ps1 restaurer -Archive E:\Sauvegardes\….relicbox.age -Simulation
./relicbox.ps1 restaurer -Archive E:\Sauvegardes\….relicbox.age
```

Les éléments sensibles (clés SSH, jetons, Wi-Fi) sont décochés par défaut : pensez à les ajouter avec `choisir`. `analyser -Detail` montre ce qui est coché.

La restauration affiche toujours une simulation et demande confirmation. Elle enregistre ensuite une copie chiffrée de tout ce qu'elle remplace.

## Tests

```powershell
Install-PSResource Pester -Version '[5.5,6.0)'
Invoke-Pester tests
```

## Avancement

- [x] 1. Spécification
- [x] 2. Découverte en ligne de commande
- [x] 3. Modules de base et archive chiffrée
- [ ] 4. Moteur restic, destination locale puis Google Drive
- [ ] 5. Planification
- [ ] 6. Interface graphique
- [ ] 7. Catalogue, documentation et modèle de module
- [ ] 8. Tests en machine virtuelle

## Clé de récupération

RelicBox crée une clé de récupération que vous devez enregistrer vous-même dans un gestionnaire de mots de passe. Sans elle, une sauvegarde ne peut pas être ouverte depuis un nouveau compte.

## Licence

[MIT](LICENSE)
