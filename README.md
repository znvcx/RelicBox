# RelicBox

Outil de sauvegarde et de restauration de la configuration d'un PC Windows 11 : logiciels, réglages et fichiers de configuration. On coche ce qu'on veut garder, l'outil le sauvegarde chiffré, puis le remet en place sur un nouveau PC ou un nouveau compte Windows.

> **État : spécification en cours de validation.** Il n'y a encore rien à installer.

- [Cahier des charges](docs/cahier-des-charges.md)
- [Spécification](docs/specification.md)
- [Schémas JSON](schemas) et [exemples](examples)

## Avancement

- [ ] 1. Spécification (rédigée, à valider)
- [ ] 2. Découverte en ligne de commande
- [ ] 3. Modules de base et archive chiffrée
- [ ] 4. Moteur restic, destination locale puis Google Drive
- [ ] 5. Planification
- [ ] 6. Interface graphique
- [ ] 7. Catalogue, documentation et modèle de module
- [ ] 8. Tests en machine virtuelle

## Clé de récupération

RelicBox générera une clé de récupération que vous devrez enregistrer vous-même dans un gestionnaire de mots de passe. Sans elle, une sauvegarde ne peut pas être ouverte depuis un nouveau compte.
