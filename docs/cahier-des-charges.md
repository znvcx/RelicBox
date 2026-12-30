# Projet : outil de sauvegarde et restauration de configuration Windows

> **Précision apportée après rédaction** : la clé de récupération (section 3.3) est enregistrée dans un gestionnaire de mots de passe, à la charge de l'utilisateur. Cette règle remplace « fichier ou impression ».

## 1. Objectif

Construire un outil graphique pour Windows 11 qui :
- inventorie les logiciels, réglages et fichiers de configuration d'un PC ;
- permet de cocher ou décocher ce qu'on sauvegarde ;
- sauvegarde automatiquement, de façon incrémentielle et chiffrée, sur une destination choisie (Google Drive, clé USB, dossier réseau, disque externe) ;
- restaure cette configuration sur un nouveau PC ou sur un nouveau compte Windows.

Le principal cas d'usage : l'utilisateur crée un nouveau compte Windows (il n'y a pas de renommage de compte ni de dossier utilisateur à gérer), puis lance l'outil pour retrouver ses logiciels, réglages et fichiers de configuration.

L'outil doit être **évolutif** et utilisable par d'autres personnes, dont la configuration sera différente. Il doit donc être conçu comme une plateforme de modules, et non comme un script figé pour un seul PC.

## 2. Contraintes

- Windows 11 (Pro). Prévoir la compatibilité avec Windows 10 si possible.
- Ne pas nécessiter de droits administrateur pour les fonctions de base. Les modules qui en exigent (services système, Wi-Fi, imprimantes partagées) doivent le signaler et demander une élévation explicite.
- Aucune donnée de l'utilisateur n'est envoyée ailleurs que vers la destination qu'il a choisie. Seul le comptage des utilisateurs, soumis à son accord, sort de ce cadre : nom et version du logiciel, numéro tiré au hasard.
- Interface en français, avec système de traduction (fichiers de langue séparés) pour ajouter l'anglais plus tard.
- Pas de renommage de compte ni de dossier utilisateur. Les chemins sont toutefois stockés **relativement à `%USERPROFILE%`** (et aux autres variables d'environnement), afin que la restauration fonctionne dans un nouveau compte, quel que soit son nom.
- Le code doit être clair, documenté, testé, et versionné (Git).

## 3. Architecture

### 3.1 Cœur (core)
- Chargement des modules, interface graphique, moteur de sauvegarde, journalisation, planification.
- Le cœur ne contient aucune logique propre à une application.

### 3.2 Modules (plugins)
Chaque module est un dossier contenant :
- `module.json` : identifiant, nom (traduit), catégorie, description, coché par défaut ou non, exige admin ou non, contient des secrets ou non, version du format ;
- un script (PowerShell) avec quatre fonctions : `Detect` (ce qui est présent), `Collect` (ce qu'il faut sauvegarder), `Restore` (comment le réinstaller ou le réappliquer), `Verify` (le résultat est-il bien en place ?).

Ajouter un module ne doit jamais demander de modifier le cœur. Un schéma JSON valide chaque `module.json` au chargement.

### 3.3 Sauvegarde
- Moteur : **restic** (ou kopia) appelé en ligne de commande, avec **rclone** pour Google Drive.
- Dépôt chiffré, déduplication, sauvegardes incrémentielles, politique de rétention configurable (par défaut : 7 quotidiennes, 4 hebdomadaires, 6 mensuelles).
- Un mode « archive » (fichier `.zip` chiffré avec `age` ou AES-256) reste disponible pour une clé USB ou une copie ponctuelle.
- Les mots de passe du dépôt sont stockés dans le Gestionnaire d'identifiants Windows. L'outil doit **imposer à l'utilisateur de sauvegarder une clé de récupération** (fichier ou impression) : sans elle, la sauvegarde est perdue en cas de perte du mot de passe.

### 3.4 Planification
- Tâche planifiée Windows, créée par l'outil : sauvegarde quotidienne, et/ou à l'ouverture de session.
- Exécution en tant que l'utilisateur courant, sans droits administrateur.
- Notification discrète en cas d'échec ou après une sauvegarde réussie.

## 4. Découverte (inventaire)

Le module de découverte scanne le PC et propose une liste à cocher. Sources :
- logiciels : `winget list`, clés `Uninstall` du registre (HKLM et HKCU), applications du Microsoft Store (`Get-AppxPackage`) ;
- raccourcis : Bureau, menu Démarrer, barre des tâches (éléments épinglés) ;
- fichiers de configuration : dotfiles dans `%USERPROFILE%` (`.gitconfig`, `.ssh`, `.npmrc`, etc.), dossiers `AppData\Roaming` et `AppData\Local` avec taille estimée, listés par application ;
- paramètres Windows : clés de registre utilisateur courantes (thème, souris, clavier, Explorateur, barre des tâches, associations de fichiers) ;
- système : tâches planifiées (hors Microsoft), éléments de démarrage, variables d'environnement utilisateur, profils Wi-Fi, imprimantes, polices installées, fonctionnalités Windows activées ;
- navigateurs : profils détectés, extensions installées (liste uniquement) ;
- éléments non reconnus : une catégorie « À classer » regroupe ce que aucun module ne connaît, pour que l'utilisateur décide.

Le résultat est un inventaire JSON, réutilisable et comparable d'une fois sur l'autre. Il permet aussi de voir ce qui a changé depuis la dernière sauvegarde.

## 5. Modules initiaux

| Module | Contenu | Secret | Admin |
|---|---|---|---|
| Logiciels winget | Liste et réinstallation | Non | Parfois |
| Microsoft Store | Liste des applications | Non | Non |
| Dotfiles | `.gitconfig`, `.ssh/config`, `.npmrc`, etc. | Clés SSH et jetons : oui | Non |
| Paramètres Windows | Clés de registre utilisateur choisies | Non | Non |
| Raccourcis et épinglés | Bureau, Démarrer, barre des tâches | Non | Non |
| Wi-Fi | Profils réseau | Oui | Oui |
| Imprimantes | Liste et pilotes | Non | Oui |
| Tâches planifiées | Tâches utilisateur | Non | Non |
| Variables d'environnement | Variables utilisateur | Parfois | Non |
| Navigateurs | Favoris, extensions (liste), paramètres | Non | Non |
| VS Code | Paramètres, extensions | Non | Non |
| Windows Terminal, PowerShell | Profils, `$PROFILE` | Non | Non |
| Polices | Polices utilisateur | Non | Non |
| AppData par application | Dossiers choisis, avec exclusions (caches) | Parfois | Non |

Tous les modules sont **décochables**. Les caches, journaux, `node_modules`, `.git` de projets, et les dossiers de jeux sont exclus par défaut.

## 6. Interface graphique

- Fenêtre unique à quatre entrées : **Accueil**, **Sauvegarder**, **Restaurer**, **Réglages**.
- Sauvegarder et Restaurer sont des assistants : une étape à la fois, dans l'ordre, avec un seul bouton principal.
- Choix des éléments : RelicBox trie tout, explique ce qu'il garde ou laisse de côté, et ne pose qu'une question : garder ou non les éléments sensibles. Une fois ce tri validé, les sauvegardes automatiques le refont et ajoutent les nouveautés utiles. La liste complète reste accessible, avec les groupes à gauche et les éléments cochables à droite.
- Pour chaque élément : nom, description, taille estimée, état (détecté / absent), option « sensible » visible.
- Une fois configuré : état de la sauvegarde et **Sauvegarder maintenant** dès l'accueil. Chaque réglage se modifie seul, sans refaire l'assistant.
- Mode simulation visible avant toute restauration.
- Aucune action destructive sans confirmation.

## 7. Restauration

- L'utilisateur choisit une sauvegarde (par date) et les modules à restaurer.
- **Simulation obligatoire** : liste des installations, fichiers écrasés, clés modifiées.
- Création d'un point de restauration Windows avant toute modification.
- Restauration module par module, avec journal et rapport final : réussi, échoué, à faire à la main.
- Idempotence : relancer la restauration ne doit rien casser.
- Les éléments non restaurables (activation, DPAPI, pilotes spécifiques au matériel) sont listés dans le rapport.

## 8. Sécurité

- Aucun secret en clair hors du dépôt chiffré.
- Journaux expurgés : aucun mot de passe, jeton ou clé dans les logs.
- Les modules marqués « secret » ne peuvent être sauvegardés que si le dépôt est chiffré.
- Vérification de l'intégrité des sauvegardes (`restic check`) à intervalle régulier.
- Aucune exécution de code téléchargé sans validation explicite (pour les modules communautaires).

## 9. Évolutivité

- Les modules sont des dossiers indépendants, installables et désinstallables depuis l'interface.
- Un catalogue de modules (fichier JSON versionné) peut être mis à jour sans changer le cœur.
- Une commande permet de créer un nouveau module à partir d'un modèle.
- Les modules ont une version : le cœur sait quelle version du format de sauvegarde est utilisée.

## 10. Tests

- Tests unitaires (Pester) pour le cœur et chaque module.
- Tests d'intégration : sauvegarde et restauration dans **Windows Sandbox** ou une machine virtuelle, avec création d'un nouveau compte.
- Scénario de référence : sauvegarde sur le compte A, restauration sur le compte B, comparaison de l'inventaire avant et après.

## 11. Étapes de livraison

1. **Spécification** : schéma `module.json`, format de sauvegarde, format de l'inventaire. Validation avant de coder.
2. **Découverte** en ligne de commande, avec export JSON.
3. **Modules de base** et export/import en archive chiffrée, en ligne de commande.
4. **Moteur restic** avec destination locale, puis Google Drive via rclone. Sauvegarde incrémentielle et rétention.
5. **Planification** par tâche planifiée.
6. **Interface graphique** WPF (ou équivalent), avec cases à cocher, simulation et journal.
7. **Catalogue de modules, documentation, modèle de module.**
8. **Tests en machine virtuelle**, incluant la restauration sur un nouveau compte.

## 12. Hypothèses par défaut (à confirmer)

- Langage : PowerShell 7 pour le cœur et les modules, WPF pour l'interface, sans dépendance hors winget, restic, rclone.
- Stockage Drive : dossier dédié dans Google Drive, avec dépôt restic à l'intérieur.
- Sauvegarde : quotidienne à 12 h et à l'ouverture de session, avec rétention par défaut.
- Chiffrement : systématique pour les dépôts distants.
- L'agent doit demander une confirmation avant toute action qui modifie le système réel de l'utilisateur (installation de logiciels, modification du registre, création de tâches planifiées).

## 13. Ce qui est hors périmètre

- Renommage de compte ou de dossier utilisateur.
- Sauvegarde d'images disque complètes (à faire avec un outil dédié, comme Macrium Reflect ou la sauvegarde système Windows).
- Migration de données de jeux (seule la liste et la configuration sont concernées).
- Réactivation de licences Windows ou de logiciels.
