Un index partiel n'indexe que les lignes qui remplissent une condition. Il est plus petit, donc plus rapide à lire et à tenir à jour.

Imagine une table de messages où presque tout est `done`. Tu ne cherches jamais que les quelques messages encore en attente. Un index complet contient un million d'entrées pour en trouver trois ; l'index partiel n'en contient que trois.

La condition doit apparaître **telle quelle** dans la requête, sinon SQLite ne sait pas qu'il peut s'en servir. C'est l'erreur la plus fréquente : on écrit `status != 'done'` dans l'index, puis `status IN ('queued', 'running')` dans la requête, et l'index dort.

Deux signes qu'il t'en faut un :

* la même condition revient dans la plupart de tes requêtes ;
* elle élimine plus de neuf lignes sur dix.

Pour vérifier, `EXPLAIN QUERY PLAN` doit dire `USING INDEX`, et pas `SCAN`.
