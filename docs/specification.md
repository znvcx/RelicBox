# Spécification RelicBox, version 1

Statut : **validée le 29 décembre 2026** (étape 1 du [cahier des charges](cahier-des-charges.md)).

Les formats sont définis par trois schémas JSON, qui font foi :

| Format | Schéma | Exemple |
|---|---|---|
| Déclaration de module | [`module.schema.json`](../schemas/module.schema.json) | [`module.json`](../examples/module.json) |
| Inventaire | [`inventory.schema.json`](../schemas/inventory.schema.json) | [`inventory.json`](../examples/inventory.json) |
| Manifeste de sauvegarde | [`manifest.schema.json`](../schemas/manifest.schema.json) | [`manifest.json`](../examples/manifest.json) |

## 1. Principes communs

- JSON en UTF-8, dates en UTC, `schemaVersion` entier dans chaque document.
- Le cœur lit toutes les versions passées d'un format. Il refuse une version plus récente que lui et demande une mise à jour.
- Un élément a un identifiant stable `module:clé`, par exemple `winget:Git.Git`. La sélection de l'utilisateur et la comparaison d'inventaires reposent dessus.
- Les chemins sont portables : `{Racine}/sous/dossier`, sans `..`. Racines : `UserProfile`, `RoamingAppData`, `LocalAppData`, `Desktop`, `Documents`, `StartMenu`, `Fonts`, `ProgramData`.
- Bureau et Documents ont leur propre racine, car OneDrive les déplace souvent hors de `%USERPROFILE%`.

## 2. Modules

Un module est un dossier contenant `module.json`, un script (`module.ps1`) et ses tests. Le script expose quatre fonctions.

| Fonction | Rôle | Peut modifier le système |
|---|---|---|
| `Detect` | Renvoie les éléments présents | Non |
| `Collect` | Renvoie les entrées à sauvegarder pour les éléments cochés | Non |
| `Restore` | Phase `Plan` : renvoie la liste des opérations. Phase `Apply` : exécute une opération `module.action` | Phase `Apply` seulement |
| `Verify` | Compare l'état réel à l'état attendu, élément par élément | Non |

`Detect` renvoie des objets créés par `New-RBItem`. Un fichier dont le contenu ressemble à un secret est marqué sensible par le cœur, même si le module ne l'a pas prévu. `New-RBClaim` déclare un dossier connu mais volontairement non proposé (cache, jeu), pour qu'il n'aille pas dans « À classer ».

`Collect` ne copie rien : il décrit des entrées (`file`, `directory`, `registry`, `env`, `data`) et le cœur les enregistre.

`Restore -Phase Plan` renvoie des opérations d'une liste fermée :

| Opération | Exécutée par |
|---|---|
| `file.write`, `registry.set` (HKCU seulement), `env.set`, `package.install` | le cœur |
| `module.action` : action propre au module, avec un libellé affiché dans la simulation | le module |
| `manual` : consigne pour l'utilisateur, reprise dans le rapport | personne |

La simulation affiche ce plan, et la restauration exécute le même plan. Une opération dont le résultat est déjà en place est sautée, ce qui rend la restauration répétable.

`admin` se déclare séparément pour `detect`, `collect` et `restore`. `secrets` vaut `never`, `sometimes` ou `always` ; avec `sometimes`, chaque élément porte son propre drapeau `sensitive`. En cas de doute, un module marque l'élément comme sensible.

**Limite à connaître** : un module est du code PowerShell exécuté avec les droits de l'utilisateur. La liste fermée d'opérations rend un module lisible et contrôlable, mais n'isole pas un module malveillant. Un module communautaire n'est donc installé qu'après vérification de son empreinte SHA-256 dans le catalogue, affichage de son code et accord explicite.

## 3. Inventaire

- Il ne contient jamais la valeur d'un secret, ni l'empreinte d'un élément sensible : l'empreinte d'un secret court permettrait de le deviner.
- `state: absent` désigne un élément coché auparavant et qui n'existe plus.
- Un élément qu'aucun module ne connaît a `module: null` et la catégorie `unclassified` (« À classer »). Il est décoché par défaut (`defaultSelected`), mais le tri automatique le garde s'il pèse moins de 100 Mo et appartient à un logiciel installé ou a été modifié depuis moins de 90 jours. Gardé, son dossier est copié tel quel. Si un secret y est repéré, il rejoint les éléments sensibles.
- La comparaison de deux inventaires donne les éléments ajoutés, supprimés et modifiés. Si un module n'a pas pu finir, ses éléments manquants sont « non vérifiés », pas « supprimés ».
- Si le tri a été validé, la sauvegarde automatique le refait, respecte les choix explicites et ajoute les nouveautés retenues. Si des éléments sauvegardés par les modules sont nouveaux par rapport à la liste des éléments déjà vus, la notification en indique le nombre.
- Sans tri validé, si une liste d'éléments déjà vus est disponible, les nouveaux éléments retenus par défaut ou par un motif d'inclusion sont signalés et attendent un choix. Une inclusion par identifiant exact suffit pour les sauvegarder.

## 4. Sauvegarde

### 4.1 Dépôt restic

Chaque exécution crée deux instantanés, avec le même horodatage :

1. `kind:files` : les fichiers, lus directement à leur emplacement ;
2. `kind:manifest` : le manifeste, envoyé à restic par l'entrée standard. Il contient l'identifiant de l'instantané des fichiers.

Chaque compte Windows a son propre mot de passe d'accès au dépôt. La lecture se fait sans verrou, pour qu'un compte sans droit d'écriture puisse restaurer.

Les deux portent les étiquettes `relicbox` et `profile:<profileId>`. Une sauvegarde sans manifeste est incomplète et n'est jamais proposée à la restauration.

Les valeurs secrètes extraites par un module (clé Wi-Fi, variable d'environnement) passent par le manifeste, donc de la mémoire à restic, sans fichier temporaire en clair.

**Rétention** : la politique (7 quotidiennes, 4 hebdomadaires, 6 mensuelles) s'applique aux manifestes du profil courant. Les instantanés de fichiers qu'aucun manifeste conservé ne cite sont ensuite supprimés. `prune` et `check` tournent chaque semaine. Un nouveau compte a un nouveau `profileId` et ne purge donc jamais les sauvegardes de l'ancien.

**Fichiers verrouillés** : sans droits administrateur, restic ne peut pas lire un fichier ouvert en exclusivité. La sauvegarde est alors `partial` (code de sortie 3 de restic) et les fichiers manquants sont listés.

### 4.2 Google Drive

rclone écrit directement dans un dossier dédié. Le dépôt ne doit pas se trouver dans un dossier synchronisé par Google Drive pour ordinateur, sous peine de corruption. RelicBox utilise son propre fichier de configuration rclone, chiffré, car il contient le jeton d'accès, et la portée `drive.file`, qui limite l'accès aux fichiers créés par l'outil.

### 4.3 Archive ponctuelle

Fichier `<date>.relicbox.age` : un `tar.gz` chiffré avec age, écrit et relu en flux.

```text
files/UserProfile/.gitconfig
files/RoamingAppData/...
manifest.json
```

Le cahier des charges prévoyait un zip. Mais un zip ne se lit pas en flux : il aurait fallu l'écrire déchiffré sur le disque pour restaurer.

Toute l'archive est relue et authentifiée avant la moindre modification. Une archive tronquée ou modifiée est refusée. Le fichier porte un nom provisoire jusqu'à ce qu'il soit complet.

## 5. Clé de récupération

La clé de récupération est conservée **dans un gestionnaire de mots de passe, sous la responsabilité de l'utilisateur**. RelicBox ne l'enregistre pas, ne l'imprime pas et ne peut pas la retrouver.

- C'est une identité age (`AGE-SECRET-KEY-PQ-1…`, résistante aux ordinateurs quantiques, ou `AGE-SECRET-KEY-1…` avec une ancienne version d'age). Elle sert de second mot de passe au dépôt restic et déchiffre les archives : l'utilisateur n'a qu'un secret à garder.
- Le mot de passe principal du dépôt est aléatoire et stocké dans le Gestionnaire d'identifiants Windows. Il sert aux sauvegardes automatiques.
- Seule la partie publique de la clé est conservée par RelicBox. Elle suffit pour créer une archive, pas pour l'ouvrir.

Parcours à la première configuration :

1. RelicBox affiche la clé et propose de la copier, en l'excluant de l'historique du presse-papiers.
2. L'utilisateur l'enregistre dans son gestionnaire de mots de passe.
3. Il la recolle depuis ce gestionnaire. Tant qu'elle ne correspond pas, aucune sauvegarde n'est possible.
4. Le presse-papiers est vidé et la clé effacée de l'interface.

La clé est redemandée pour ajouter une destination et pour restaurer depuis un autre compte. Le nouveau compte ne peut pas lire le Gestionnaire d'identifiants de l'ancien : **la clé est donc indispensable dans le cas d'usage principal**. Si elle est perdue et que l'ancien compte n'existe plus, les sauvegardes sont irrécupérables.

## 6. Restauration

1. Ouvrir la destination avec la clé de récupération, choisir une sauvegarde et les modules.
2. Afficher la simulation, puis demander confirmation.
3. Demander l'élévation pour créer le point de restauration Windows.
4. Copier les fichiers et valeurs qui vont être modifiés dans un instantané `kind:undo`.
5. Exécuter module par module, vérifier, produire le rapport : réussi, échoué, à faire à la main.

**Point de restauration.** Il exige les droits administrateur, la protection du système peut être désactivée, et Windows n'en crée par défaut qu'un par 24 heures. S'il échoue, RelicBox le dit et demande s'il faut continuer. Il ne protège pas les fichiers personnels : c'est l'instantané `kind:undo` qui permet de revenir en arrière.

**Élévation.** Si le nouveau compte est un compte standard, l'élévation se fait sous l'identité d'un *autre* compte, dont `HKCU` et `%USERPROFILE%` sont différents. Le processus élevé n'exécute donc que des opérations sur la machine. Tout ce qui touche au profil reste dans le processus normal.

**Changement de compte.** Dans le registre, les variables d'environnement et les tâches planifiées, les dossiers de l'ancien compte sont remplacés par ceux du nouveau. Le contenu des fichiers n'est pas modifié : un chemin écrit dans un fichier de configuration, ou la cible d'un raccourci, garde l'ancien nom de compte. Le `PATH` est complété, jamais remplacé.

**Annulation.** La copie d'annulation est une archive ordinaire, à restaurer avec la même clé. Elle remet les valeurs remplacées, mais ne supprime pas ce que la restauration a ajouté.

**Droits administrateur.** Une opération qui en demande est classée « à faire à la main » si RelicBox tourne sans eux.

### Ce qui ne sera pas restauré automatiquement

| Élément | Raison | Traitement |
|---|---|---|
| Associations de fichiers | Protégées par une empreinte et par le pilote UCPD | Liste à refaire à la main |
| Épinglés de la barre des tâches et du menu Démarrer | Pas d'interface publique pour les réappliquer | Au mieux, sinon liste |
| Mots de passe et cookies des navigateurs, données DPAPI | Chiffrés pour l'ancien compte | Synchronisation du navigateur |
| Applications Microsoft Store absentes de winget | Pas d'installation automatisable | Lien vers la fiche |
| Favoris du compte Google, favoris de Firefox, préférences des navigateurs | Les écraser abîmerait un profil neuf | Déposés dans `{LocalAppData}/RelicBox/a-importer` |
| Pilotes d'imprimante, licences | Liés au matériel ou à l'éditeur | Liste |

## 7. Planification

Tâche sous l'utilisateur courant, sans élévation : chaque jour à 12 h, rattrapée si le PC était éteint, et à l'ouverture de session. Un verrou empêche deux exécutions simultanées. Si Windows refuse le déclencheur d'ouverture de session à un compte standard, un raccourci dans le dossier Démarrage le remplace ; ce point est à vérifier à l'étape 5.

## 8. Journaux

Journaux JSON Lines dans `{LocalAppData}/RelicBox/logs`, conservés 30 jours. Ils portent des identifiants d'éléments et des résultats, jamais de valeurs. Les secrets connus de l'exécution en cours sont masqués avant écriture, y compris dans la sortie des outils externes.

## 9. Organisation prévue du dépôt

```text
src/core/        cœur PowerShell 7, sans logique propre à une application
src/ui/          interface WPF
src/lang/        fr.json, puis en.json
modules/<id>/    module.json, module.ps1, tests
schemas/         schémas JSON
templates/       modèle de module
tests/           tests Pester et d'intégration
```

## 10. Vérifications faites

Essais avec restic 0.20.0, PowerShell 7.7.1 et age, sur des données factices :

- ajout de la clé de récupération par l'entrée standard, puis ouverture du dépôt avec cette seule clé ;
- manifeste sauvegardé par l'entrée standard et relu ;
- restauration du dossier d'un compte dans celui d'un autre (`restic restore <id>:<sous-dossier>`) ;
- code de sortie 3 si une source est illisible ;
- déchiffrement age avec une clé fournie par l'entrée standard ;
- validation JSON Schema 2020-12 par `Test-Json`, sans dépendance.

Restent à vérifier en conditions réelles : Google Drive, Windows 10, enregistrement de la tâche planifiée, point de restauration, élévation depuis un compte standard.

## 11. Décisions validées

1. **Moteur** : restic plutôt que kopia.
2. **Clé unique** : une identité age commune au dépôt et aux archives.
3. **Secrets** : éléments sensibles détectés mais décochés par défaut.
4. **Dépendances** : winget, restic, rclone et age ; Pester 5 pour le développement.
5. **Licence** : MIT.
