Le nettoyage manquait dans le script. Je l'ai remis juste après la copie, pour qu'une copie ratée n'efface jamais rien :

```bash
#!/usr/bin/env bash
set -euo pipefail

export RESTIC_REPOSITORY=/mnt/backup/restic
restic backup /srv --exclude-file=/etc/restic/exclude --tag nightly

# Only prune once the copy is safe.
restic forget --keep-daily 7 --keep-weekly 4 --keep-monthly 6 --prune
restic check --read-data-subset=2%
```

Trois choses changent :

1. `set -euo pipefail` arrête tout à la première erreur.
2. `restic forget` garde **7 jours**, **4 semaines** et **6 mois**.
3. `restic check` relit 2 % des données au hasard, pour repérer un disque qui faiblit.

Le prochain passage est à 3 h. Tu recevras une notification seulement s'il échoue.
