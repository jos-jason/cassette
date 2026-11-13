# Cassette server

The sync server is stock [PocketBase](https://pocketbase.io) plus the
migrations in `pb_migrations/`. The full setup (docker-compose, Caddy,
self-hosting guide) comes in Phase 7; for now this is enough to run it
locally.

## Run locally

```bash
pocketbase serve --http=127.0.0.1:8090 --dir=pb_data --migrationsDir=server/pb_migrations
```

Migrations apply themselves on start. Create accounts in the admin UI at
http://127.0.0.1:8090/_/.

## Collections so far

- `blobs`: one per audio or art file a user has uploaded, keyed by the
  SHA-256 of the whole file, with its size, chunk size and chunk count.
  `complete` is set once every chunk is up.
- `blob_chunks`: the file's 8 MB pieces, one file per record, unique on
  `(blob, idx)`, write-once, downloadable only with a file token.

Every rule limits records to their owner, so no one can see another
person's library. The client side is `lib/sync/pocketbase/blob_transfer.dart`.

## Testing big uploads

`tool/blob_spike.dart` uploads and downloads real files, with
`--crash-after N` to simulate the app being killed. `tool/flaky_proxy.dart`
sits in front of the server and cuts connections at random.
