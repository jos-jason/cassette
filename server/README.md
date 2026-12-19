# Cassette server

A Cassette server keeps your library, places, bookmarks and (if you want)
your audio in step between your devices, and your friends' between
theirs. Nobody sees anyone else's library. If you'd rather not run a
server, the app can also sync through a folder (Dropbox, iCloud Drive,
Syncthing).

It is stock [PocketBase](https://pocketbase.io) plus the migrations in
`pb_migrations/` and one small hooks file in `pb_hooks/`.

## What you need

- A machine that stays on: a small VPS, or a computer or NAS at home.
- [Docker](https://docs.docker.com/get-docker/) with Compose.
- A domain name, or a subdomain, pointing at that machine.
- Ports 80 and 443 reachable from the internet (for the certificate and
  the app). See "At home without open ports" below otherwise.
- Disk for the audio: an audiobook is often 200–600 MB, and each person's
  copy is stored once per account. Fifty books is roughly 20 GB.

## First start

Copy this `server/` folder to the machine, then in it:

```bash
cp .env.example .env
```

Edit `.env` and set `CASSETTE_DOMAIN`. Then:

```bash
docker compose up -d --build
```

Make yourself the admin:

```bash
docker compose exec cassette /pb/pocketbase superuser upsert you@example.com 'a-long-password' --dir=/pb/pb_data
```

Open `https://your-domain/_/`, sign in, and:

1. Under **Collections → users**, add an account for each person (email
   and password). Nobody can register on their own.
2. Under **Settings → Application**, set "User IP proxy headers" to
   `X-Forwarded-For`, so the server sees each visitor's address and not
   Caddy's.

In the app: **Sync → Sync through a Cassette server**, with
`https://your-domain` and the email and password.

Sign-ins last 60 days and the app renews its own each time it syncs.
Changing someone's password signs their devices out.

## Backups

Everything is in the `pb_data` volume. In the admin UI, **Settings →
Backups** makes a zip of it, on a schedule if you like, and can restore
one. The zip includes the audio, so it can be large. Keep a copy on
another machine.

To copy the whole volume by hand, stop the server first:

```bash
docker compose stop cassette
docker compose cp cassette:/pb/pb_data ./backups
docker compose start cassette
```

To restore such a copy onto a stopped server:

```bash
docker compose cp ./backups/. cassette:/pb/pb_data
```

## Upgrading

Make a backup, get the new `server/` files (keep your `.env`), then:

```bash
docker compose up -d --build
```

New migrations apply themselves on start. The app says so when the server
is older or newer than it can work with, so update both around the same
time.

## Box art made by the server (optional)

The app can make a box-art picture from a prompt. Without setting anything
here, each device uses a Gemini key typed into it. If you set a maker
here instead, the key (or the address and login of your own model) lives
only on the server, and every device that syncs with it can make box art
with no setup. In `.env`, pick one:

- `CASSETTE_BOX_ART=gemini` and `CASSETTE_GEMINI_KEY=...`. Google bills
  that key for each picture.
- `CASSETTE_BOX_ART=openai` and `CASSETTE_IMAGE_URL=http://host:port`, for
  a server with an OpenAI-style images API (LocalAI, Open WebUI and
  others). It must be able to answer with `b64_json`.
- `CASSETTE_BOX_ART=a1111` and `CASSETTE_IMAGE_URL=http://host:port`, for
  AUTOMATIC1111 or Forge (`/sdapi/v1/txt2img`).

For the last two, set `CASSETTE_IMAGE_TOKEN`, or `CASSETTE_IMAGE_USER` and
`CASSETTE_IMAGE_PASSWORD`, if that server wants a login, and
`CASSETTE_IMAGE_MODEL` if it needs a model name. The picture size defaults
to `1408x256` (`CASSETTE_IMAGE_SIZE`); the app crops the middle to the
box's 5.5 : 1 shape. Each account may make 4 pictures a minute
(`CASSETTE_BOX_ART_PER_MINUTE`).

Run `docker compose up -d --build` again after changing these. The
service needs to reach the image maker from inside Docker, so use the
machine's network address (not `localhost`) for a model running beside it.
A picture can take a minute or more.

## Storing audio somewhere cheaper (optional)

A VPS disk is costly for hundreds of GB. PocketBase can keep files on any
S3-compatible store (Backblaze B2, for example): **Settings → Files
storage**. Turn it on before people upload, because files already on disk
are not moved for you. The database stays in `pb_data`, so it still needs
backing up.

## At home without open ports

If your connection can't take incoming connections, use a tunnel
(Tailscale or Cloudflare Tunnel, for example) to reach the `cassette`
service on port 8090, and leave the `caddy` service out. Note that a
tunnel may limit request size: each piece of audio is 8 MB.

### Synology NAS with Tailscale (one working setup)

This is how it runs on a Synology NAS that already hosts a PocketBase for
other apps:

- **HTTPS comes from Tailscale Serve**, not Caddy. The address is
  `https://<nas-name>.<tailnet>.ts.net:8443` (yours differs). Only devices
  on your tailnet reach it, so Tailscale must be switched on, on phones
  too. The 8 MB audio pieces pass through fine.
- **Migrations and hooks are mounted** from the project folder
  (`pb_migrations/`, `pb_hooks/`) rather than copied into the image, and
  PocketBase starts with `--hooksDir=/pb/pb_hooks`.
- **If the data folder already belongs to root**, run PocketBase as root
  too. Switching to the image's `pb` user (uid 1000) would make the
  database read-only.
- **It shares the `users` collection** with the other apps, so one account
  works in all of them. The sign-in migration lengthens sign-ins on that
  collection to 60 days for every app; remove
  `pb_migrations/1763100000_sign_in.js` if you don't want that.
- **Copied migration files must stay identical** to this repository's.
  After an upgrade, check that the file really was replaced (compare sizes
  or checksums); a skipped overwrite leaves the server on the old version.
- **Backups include all uploaded audio.** Nightly backups of a large
  library can fill the volume, so check the free space before uploading
  many books.
- To check that it works from outside, open
  `https://<nas-name>.<tailnet>.ts.net:8443/api/cassette/info`. It should
  answer `{"app":"cassette","schema":1,...}`.

## What has been tested

The migrations, hooks, sync, uploads, live updates and the cleanup have
been run against PocketBase 0.40.6 on a Mac. The Docker setup and Caddy
have **not** been run yet, nor any server on the public internet.

## Run locally, without Docker (for development)

```bash
pocketbase serve --http=127.0.0.1:8090 --dir=pb_data \
  --migrationsDir=server/pb_migrations --hooksDir=server/pb_hooks
```

Migrations apply themselves on start. The hooks file has to be there too:
without it the app says the server doesn't look like a Cassette server.
Make an admin with
`pocketbase superuser upsert you@example.com <password> --dir=pb_data`,
then add accounts at http://127.0.0.1:8090/_/.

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

The app listens to the realtime stream of `changes`
(`lib/sync/pocketbase/pb_realtime.dart`) while it's on screen, and syncs
when another device has stored something.

A daily job deletes uploads that were never finished and have had nothing
new for 14 days (`CASSETTE_UPLOAD_DAYS`).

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
