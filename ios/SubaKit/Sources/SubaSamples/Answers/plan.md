# Migrer vers le nouveau serveur

Je te propose trois étapes. Aucune ne coupe un service plus de deux minutes.

## 1. Préparer

- Installer le système sur le disque NVMe
  - partition chiffrée, déverrouillée par la puce TPM
  - `/srv` sur un volume séparé
    - instantanés toutes les heures
    - 14 jours gardés
- Copier les données une première fois, à froid
- Vérifier les droits :
  1. les fichiers appartiennent à `media:media`
  2. les sockets restent à `root`

## 2. Basculer

- [x] Baisser la durée du DNS à 60 s
- [x] Prévenir la famille
- [ ] Arrêter les écritures
- [ ] Copier ce qui a changé
- [ ] Changer l'adresse dans le proxy

## 3. Nettoyer

Attends **une semaine** avant d'effacer l'ancien disque.

> Une migration se termine quand on a restauré une copie sur la nouvelle machine, pas quand elle démarre.

---

Je commence par la partie 1 si tu es d'accord.
