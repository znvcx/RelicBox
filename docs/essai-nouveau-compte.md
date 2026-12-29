# Essai sur un compte Windows jetable

## Sur votre compte actuel

1. Lancez `RelicBox.cmd`, puis choisissez **Commencer**.
2. **Éléments** : RelicBox a déjà tout trié. Cochez **Accès et données privées** si vous voulez aussi tester ces éléments, puis **Suivant**.
3. **Clé** : **Créer ma clé**, copiez-la dans votre gestionnaire de mots de passe, puis recollez-la.
4. **Destination** : RelicBox propose vos disques. Pour cet essai, le disque de Windows (`C:\Sauvegardes`) convient, puis **Utiliser ce dossier**.
5. **Automatique** : pour un simple essai, décochez tout, puis **Suivant**.
6. **Sauvegarde** : **Sauvegarder maintenant**, puis **Copier RelicBox**. L'outil est copié dans `C:\Sauvegardes\RelicBox-application`.

## Créer le compte

Paramètres > Comptes > Autres utilisateurs > Ajouter un compte > « Je ne dispose pas des informations de connexion de cette personne » > « Ajouter un utilisateur sans compte Microsoft ».

## Sur le nouveau compte

1. Ayez votre clé de récupération à portée : gestionnaire de mots de passe en ligne ou sur votre téléphone.
2. Ouvrez `C:\Sauvegardes\RelicBox-application` et lancez `RelicBox.cmd`. Acceptez l'installation de PowerShell 7.
3. L'accueil signale la sauvegarde trouvée : **Restaurer une sauvegarde**. Collez la clé, puis **Ouvrir la sauvegarde**, choisissez la date et les éléments.
4. **Voir ce qui va changer** : lisez la simulation, puis **Restaurer**. Windows demande un accord administrateur pour le point de restauration.
5. Lisez le rapport, puis fermez et rouvrez la session.

Pour un premier essai rapide, décochez les logiciels : leur réinstallation peut être longue.

## Attention

Les logiciels s'installent souvent pour tout le PC, pas seulement pour le compte jetable. Supprimer ce compte ne les désinstalle pas.

En cas de problème, le rapport est dans `%LOCALAPPDATA%\RelicBox\reports` et le journal dans **Réglages > Journal**.
