Voici la configuration complète. La ligne qui compte est `flush_interval -1` : sans elle, le proxy garde le flux et l'app ne reçoit rien avant la fin.

```caddyfile
suba.example.com {
    reverse_proxy 127.0.0.1:8766 {
        flush_interval -1
        transport http {
            read_timeout 24h
        }
    }
    header Strict-Transport-Security "max-age=31536000; includeSubDomains; preload"
}
```

Vérifie ensuite avec :

```sh
curl -N -H "Authorization: Bearer $TOKEN" "https://suba.example.com/v1/stream?epoch=$EPOCH&after=0"
```

Tu dois voir `: ping` **tout de suite**, puis toutes les 20 secondes.
