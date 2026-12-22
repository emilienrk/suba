Le conteneur redémarre en boucle. Voici les dernières lignes :

```
2026-12-22T03:00:14Z ERROR  restic: unable to save snapshot: write /mnt/backup/restic/data/7f/7f3a: no space left on device
2026-12-22T03:00:14Z FATAL  backup.sh: exit status 1
```

**Cause** : le disque est plein à 100 %.

**Ce que j'ai vérifié**
- `df -h /mnt/backup` : 3,6 To utilisés sur 3,6 To
- `restic snapshots` : 412 copies, la plus ancienne date de mars 2024
- le script ne contient plus `restic forget` depuis le commit `a41c9e2`

**Ce que je propose**
1. Supprimer les copies de plus de 30 jours.

   Je l'ai simulé avec `--dry-run` : cela libère **272 Go**.

2. Remettre le nettoyage dans le script.
3. Vérifier une restauration, sur un seul dossier.
