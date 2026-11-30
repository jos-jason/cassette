# Cassette server

The sync server is stock [PocketBase](https://pocketbase.io) plus the
migrations in `pb_migrations/` and one small hooks file in `pb_hooks/`.
The full setup (docker-compose, Caddy, self-hosting guide) comes later
in Phase 8; for now this is enough to run it locally.

## Run locally

```bash
pocketbase serve --http=127.0.0.1:8090 --dir=pb_data \
  --migrationsDir=server/pb_migrations --hooksDir=server/pb_hooks
```

Migrations apply themselves on start. The hooks file has to be there too:
without it the app says the server doesn't look like a Cassette server.

## Accounts

Accounts are invite-only: nobody can register themselves (the migration
turns that off). Create each account in the admin UI at
http://127.0.0.1:8090/_/ under `users`, and give the person their email
and password. In the app: Sync → Sync through a Cassette server.

Sign-ins last 60 days and the app renews its own each time it syncs.
Changing someone's password signs their devices out. First make yourself an admin with
`pocketbase superuser upsert you@example.com <password> --dir=pb_data`.

## Collections so far

- `changes`: the change log devices sync through, one record per change
  to one record of the library (`entity`, `entity_id`, `hlc`, `fields`).
  The server numbers them in the order it stored them (`seq`, by the
  hook), and a device asks for "everything after N". Write-once, owner
  only, and a change that's sent twice is stored once.

- `blobs`: one per audio or art file a user has uploaded, keyed by the
  SHA-256 of the whole file, with its size, chunk size and chunk count.
  `complete` is set once every chunk is up.
- `blob_chunks`: the file's 8 MB pieces, one file per record, unique on
  `(blob, idx)`, write-once, downloadable only with a file token.

`GET /api/cassette/info` (also from the hooks file) says which schema the
server has, so the app can tell when the server is too old or too new
(`supportedServerSchema` in `lib/sync/pocketbase/pocketbase_backend.dart`).
Raise `schema` there with each migration the app depends on.

Every rule limits records to their owner, so no one can see another
person's library. The client side is `lib/sync/pocketbase/blob_transfer.dart`.

## Testing big uploads

`tool/pb_files_check.dart` sends a file through the same code the app uses
for audio (`PocketBaseBackend`), optionally stopping partway and carrying
on, fetches it back, compares hashes and deletes it from the server.

`tool/blob_spike.dart` (the earlier spike) uploads and downloads real files, with
`--crash-after N` to simulate the app being killed. `tool/flaky_proxy.dart`
sits in front of the server and cuts connections at random.

## Testing sync against a real server

```bash
CASSETTE_PB_URL=http://127.0.0.1:8090 CASSETTE_PB_EMAIL=you@example.com \
CASSETTE_PB_PASSWORD=... tool/test.sh test/sync/pocketbase_backend_test.dart
```

With those set, the tests at the bottom of that file run two devices
through the server (the account's library gets a book, a collection and
250 bookmarks). Without them they're skipped, and the same behavior is
tested against an in-memory stand-in.
