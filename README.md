# RelicBox

**Changez de PC sans rien perdre de vos habitudes.** RelicBox retrouve vos logiciels, leurs réglages et vos préférences Windows 11, les sauvegarde chiffrés, puis les remet en place sur un nouveau PC ou un nouveau compte.

![Le tri automatique : ce que vous retrouverez, la seule question posée et ce qui est laissé de côté](docs/tri.webp)

*Captures faites avec un compte inventé.*

## Ce qu'il fait

- **Il trie à votre place.** RelicBox garde l'utile, laisse le reste de côté et vous dit pourquoi. Une seule question : garder aussi vos mots de passe et vos clés, ou non.
- **Il pense à ce qu'on oublie.** Logiciels, réglages d'applications, navigateurs, éditeurs de code, terminal, polices, imprimantes, Wi-Fi, raccourcis, tâches planifiées : seize modules, et vous pouvez écrire le vôtre.
- **Vos données restent à vous.** La sauvegarde est chiffrée, et la clé de récupération reste entre vos mains. La sauvegarde va sur un disque, un dossier réseau ou Google Drive.
- **Il travaille tout seul ensuite.** Sauvegarde chaque jour ou à l'ouverture de session. Les nouveautés utiles sont ajoutées et signalées.
- **Il ne restaure jamais à l'aveugle.** Vous voyez d'abord ce qui va changer. Tout ce qui est remplacé est copié avant, chiffré lui aussi.

| La liste complète, pour choisir en détail | Le disque le plus sûr, proposé d'avance |
| --- | --- |
| ![La liste des éléments, par catégorie, avec les éléments sensibles signalés](docs/elements.webp) | ![Le choix de la destination, avec un disque externe conseillé](docs/destination.webp) |

> **État : version de test.** Toutes les fonctions prévues sont écrites et testées automatiquement, mais la restauration n'a pas encore été essayée sur un vrai compte neuf. Gardez une autre sauvegarde.

## Démarrer

1. Téléchargez le fichier ZIP de la [dernière version](https://github.com/znvcx/RelicBox/releases/latest) et décompressez-le.
2. Lancez `RelicBox.cmd`. Il propose d'installer ce qui manque : PowerShell 7, age, restic et rclone.
3. Sur l'accueil, choisissez **Commencer**. RelicBox choisit lui-même ce qui est utile et laisse le reste de côté. Il ne pose qu'une question : garder aussi vos mots de passe et vos clés, ou non. L'assistant enchaîne ensuite les étapes : éléments, clé de récupération, destination, sauvegarde automatique, puis première sauvegarde.

Pour retrouver vos affaires sur un autre PC ou un autre compte, choisissez **Restaurer une sauvegarde**.

Pour essayer la restauration sans risque : [essai sur un compte jetable](docs/essai-nouveau-compte.md).

## Documentation

- [Cahier des charges](docs/cahier-des-charges.md)
- [Spécification](docs/specification.md)
- [Créer un module](docs/creer-un-module.md)
- [Schémas JSON](schemas) et [exemples](examples)

## En ligne de commande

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
- [x] 4. Moteur restic, destination locale puis Google Drive
- [x] 5. Planification
- [x] 6. Interface graphique
- [x] 7. Catalogue, documentation et modèle de module
- [ ] 8. Essai réel sur un nouveau compte Windows

## Clé de récupération

RelicBox crée une clé de récupération que vous devez enregistrer vous-même dans un gestionnaire de mots de passe. Sans elle, une sauvegarde ne peut pas être ouverte depuis un nouveau compte.

## Participation

À la première ouverture, RelicBox demande s'il peut vous compter parmi ses utilisateurs. Sans votre accord, rien n'est envoyé. Avec, il envoie une fois par semaine au plus à [ping.zrx.one](https://ping.zrx.one/) son nom, sa version et un numéro tiré au hasard. Rien sur vous, vos logiciels ou vos sauvegardes. Le choix se change à tout moment dans les Réglages ; votre installation est alors retirée des chiffres.

## Licence

[MIT](LICENSE)
