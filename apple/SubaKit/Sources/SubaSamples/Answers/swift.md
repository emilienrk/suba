Le plantage vient d'un accès à `rows[index]` après une suppression : l'index date d'avant la mise à jour.

```swift
func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    guard let id = dataSource.itemIdentifier(for: indexPath) else { return }
    open(conversation: id)  // never keep an index across an update
}
```

Même erreur côté serveur, moins visible :

```python
async def changes(self, after: int) -> AsyncIterator[Change]:
    """Everything that moved since `after`, then what moves next."""
    for change in self._store.since(after):
        yield change
        after = change.revision
    while True:
        yield await self._queue.get()
```

J'ai lancé les tests : **214 passés**, aucun échec. Le détail est dans `reports/2026-12-22.txt`.
