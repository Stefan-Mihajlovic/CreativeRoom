# CreativeRoom Server

Run a shared library for CreativeRoom 0.1.15 or later. The server stores each project and orders live changes, so any team member can open it while the original author is away. Local documents and Mac-hosted sessions continue to work independently.

Use one instance per trusted team. Every access key grants full access to the entire library, including deletion. The operator can read the projects and embedded media. Use HTTPS for remote access and protect the data directory and backups. Display names are supplied by clients.

## Try it on one Mac

From the root of the repository, with Node.js 24 or later installed, run

```sh
cd Server
npm ci --omit=dev --ignore-scripts
umask 077
test -f .env || printf 'CR_TOKENS=%s\n' "$(openssl rand -hex 32)" > .env
node --env-file=.env server.js
```

Open http://127.0.0.1:8787/ for the dashboard. Sign in with the key after `CR_TOKENS=` in `Server/.env`. In CreativeRoom choose **Home → Settings → Server** and connect using the same address and key. The dashboard keeps the key in page memory until you reload or sign out. Never put keys in links.

New folders and documents sync automatically. Other Macs connected to the same library receive local copies in **All designs**. Use **Share on server…** to share an older document. Open the same document to edit together. The dashboard shows live editors, searches by title, filters by project, and offers **Download**, **Copy link** and **Open in CreativeRoom**. A link only identifies a document. Each teammate needs their own key. Loopback addresses work on the host Mac only.

## Share a Mac over the internet

For a local Node installation, install and configure the [ngrok agent](https://ngrok.com/docs/getting-started/) on the host. Add the following line to `Server/.env` and start with `node --env-file=.env server.js`.

```dotenv
CR_TUNNEL=ngrok
```

If the agent is outside your PATH, set `CR_NGROK_BIN` to its absolute path. On each start, CreativeRoom opens an HTTPS tunnel scoped to its own listener, checks that the public endpoint reaches this exact process, then prints the address. Find **Copy public address** on the signed-in dashboard or in **Settings → Server**. The host Mac can keep using its loopback address. Teammates enter the HTTPS address and their own key. Send keys separately from links. Every key allows reading, editing and deleting the entire library.

Keep this Mac awake and online. Stopping the server stops its tunnel. Set `CR_TUNNEL=off` and restart for local use. During a tunnel outage the library stays available locally. Check the URL after restarting and update remote clients if it changes. Dedicate the public hostname to CreativeRoom, since clients can reconnect with saved credentials. The [ngrok HTTPS service](https://ngrok.com/docs/gateway/endpoints/http) terminates TLS and can process traffic including authentication and document contents. Local request inspection is disabled. On free plans the first browser visit can show an [ngrok notice](https://ngrok.com/docs/faq/browser-warning).

For an existing public deployment, set `CR_PUBLIC_URL=https://studio.example.com` to your actual HTTPS origin. This setting takes precedence over `CR_TUNNEL`. It advertises the address and does not configure DNS or a proxy. With neither setting, the server starts without a tunnel. Docker Compose uses the publicly hosted configuration below.

## Run on a server with Docker Compose

On a host with persistent local storage, enter the repository's `Server` directory and run

```sh
umask 077
test -f .env || printf 'CR_TOKENS=%s\n' "$(openssl rand -hex 32)" > .env
docker compose up -d --build
curl -fsS http://127.0.0.1:8787/health
```

Compose binds the published port to loopback and stores SQLite in the named volume `library`. To use Node directly, follow the Mac instructions under a dedicated service account and supervise the process. Run one server process per database. Keep the database on a persistent disk. A stateless function cannot hold these live connections.

For remote access, point your hostname at the host, then put a TLS reverse proxy in front of the loopback port. For example, a Caddyfile on the same host can contain

```
studio.example.com {
    reverse_proxy 127.0.0.1:8787
}
```

Replace the hostname with your own. The proxy must allow WebSocket upgrades, forward the Authorization header, allow requests up to 65 MiB and keep idle connections open for at least 60 seconds. Do not log authorization headers. Confirm that `https://studio.example.com/health` returns `{"ok":true}` and that `/v1/projects` without a key returns HTTP 401. Give each editor the HTTPS origin and a key over a private channel. Each Mac stores its connection in Keychain.

## Operate the library

- **Access** — Set `CR_TOKENS` to comma-separated independent keys. Generate one per person with `openssl rand -hex 32`. To revoke one, remove it and restart Node or run `docker compose up -d --force-recreate`. Wait for editors to see **Synced up** before planned maintenance.
- **Configuration** — Node defaults to `HOST=127.0.0.1`, `PORT=8787` and `CR_DATA=./data`. The container uses `/data`. Keep `.env` private and out of source control.
- **Backups** — For Compose, run `docker compose stop`, then `docker compose cp creativeroom:/data/. ./backup` into a new, protected directory and `docker compose start`. For Node, stop the service and copy the entire data directory. Preserve the SQLite journal files alongside the database. Restore the complete backup into an empty data directory with write access for the service user, then start the service and check a project. Removing the volume erases the library.
- **Limits** — Projects group documents. Each document can hold up to 64 MiB of JSON including base64 media. Up to 64 connections can join a document. CPU, memory, disk and bandwidth determine practical capacity. A server key grants edit access. Use a Mac-hosted session for comment-only invitations.
- **Recovery** — Changes are acknowledged after a database commit. Independent edits merge by object ID. The last accepted edit to a property wins. The app keeps local files and retries unconfirmed edits after reconnecting. If the server and Mac both changed offline, the Mac retains the divergent version as a shared **(offline copy)**. Compare both documents before discarding any work. When upgrading a server, preserve its data directory and database identity. Back up before upgrading.
- **Tests** — After `npm ci`, run `npm test` from this directory in a repository checkout. The macOS test suite also launches a temporary loopback server when Node and the installed server dependency are available.
