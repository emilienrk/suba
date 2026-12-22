Trois sujets ce matin, le premier concerne Swift.

### 1. Swift 6.4 simplifie la concurrence
Les fonctions `async` restent sur l'acteur qui les appelle, sauf avec `@concurrent`. Moins d'annotations, et moins d'erreurs à la migration. [Lire l'annonce](https://www.swift.org/blog/)

### 2. SQLite 3.52
Les index partiels servent maintenant aux requêtes avec `OR`. Sur une base de **1,2 million de lignes**, une requête passe de 180 ms à 4 ms selon [la note de version](https://sqlite.org/changes.html).

### 3. Une faille dans un greffon de Caddy
Elle ne touche que `caddy-security` avant la 1.1.31. Tu ne l'utilises pas : *rien à faire*.

Rien d'autre ne valait le coup.
