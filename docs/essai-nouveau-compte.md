# Essai sur un compte Windows jetable

## Sur votre compte actuel

1. Lancez `RelicBox.cmd`. L'analyse démarre toute seule.
2. **Créer ma clé** : copiez-la dans votre gestionnaire de mots de passe, puis recollez-la.
3. **Destination** : choisissez un dossier que l'autre compte peut ouvrir, par exemple `C:\Sauvegardes`, puis **Utiliser ce dossier**.
4. **Sauvegarde** : cochez aussi les éléments sensibles voulus, puis **Sauvegarder maintenant**.
5. **Destination**, tout en bas : **Copier RelicBox**. L'outil est copié dans `C:\Sauvegardes\RelicBox-application`.

## Créer le compte

Paramètres > Comptes > Autres utilisateurs > Ajouter un compte > « Je ne dispose pas des informations de connexion de cette personne » > « Ajouter un utilisateur sans compte Microsoft ».

## Sur le nouveau compte

1. Ayez votre clé de récupération à portée : gestionnaire de mots de passe en ligne ou sur votre téléphone.
2. Ouvrez `C:\Sauvegardes\RelicBox-application` et lancez `RelicBox.cmd`. Acceptez l'installation de PowerShell 7.
3. **Restauration** : choisissez le dossier `C:\Sauvegardes`, collez la clé, puis **Ouvrir**, **Charger**, **Simuler**.
4. Lisez la simulation, puis **Restaurer**. Windows demande un accord administrateur pour le point de restauration.
5. Lisez le rapport, puis fermez et rouvrez la session.

Pour un premier essai rapide, décochez les logiciels : leur réinstallation peut être longue.

## Attention

Les logiciels s'installent souvent pour tout le PC, pas seulement pour le compte jetable. Supprimer ce compte ne les désinstalle pas.

En cas de problème, le rapport est dans `%LOCALAPPDATA%\RelicBox\reports` et le journal dans l'onglet **Journal**.
