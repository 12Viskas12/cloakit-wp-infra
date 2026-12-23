# cloakit-wp-infra

WordPress in Docker behind Caddy and a Cloudflare Tunnel. Caddy allows or rejects requests by IP and country, logs the reason for every decision, and blocks the WordPress paths that are most often abused. Backups go to Google Drive through restic.

No ports are open on the server. All traffic arrives through the tunnel, so the filter can't be bypassed by connecting to the host directly.

```mermaid
flowchart LR
    V[Visitor] --> CF[Cloudflare]
    CF -- tunnel --> CD[cloudflared]
    CD --> CA[Caddy<br/>filters and logs]
    CA --> WP[WordPress<br/>php 8.3 + Apache]
    WP --> DB[(MariaDB 11)]
```

## Repository layout

| Path | Purpose |
|---|---|
| `docker-compose.yml` | Four services: db, wordpress, caddy, cloudflared |
| `caddy/Caddyfile` | Rule order and proxying to WordPress |
| `caddy/lists/whitelist.caddy` | Allowed IPs. They skip the blacklist |
| `caddy/lists/blacklist.caddy` | Blocked IPs and countries |
| `caddy/lists/admin.caddy` | The IP that may open `/wp-admin` and `/wp-login.php` |
| `scripts/backup.sh` | Backs up the database, site files and configuration |
| `scripts/restore.sh` | Restores from a backup folder |
| `tests/check.sh` | Post-deploy and post-change checks |
| `.env.example` | Environment variable template |

## Requirements

- Docker with Compose v2
- A domain on Cloudflare and a tunnel with its token
- For off-site backups: `restic` and `rclone` with a remote named `gdrive`

On Arch Linux: `sudo pacman -S docker docker-compose restic rclone`.

## Setup

```bash
git clone https://github.com/12Viskas12/cloakit-wp-infra
cd cloakit-wp-infra
cp .env.example .env
```

Fill in `.env`:

| Variable | Meaning |
|---|---|
| `DOMAIN` | Site domain without `https://` |
| `MYSQL_DATABASE`, `MYSQL_USER` | WordPress database name and user |
| `MYSQL_PASSWORD`, `MYSQL_ROOT_PASSWORD` | Passwords, pick your own |
| `CF_TUNNEL_TOKEN` | Tunnel token from the Cloudflare dashboard |

In the tunnel settings (Zero Trust, Networks, Tunnels) the public hostname must point to `http://caddy:80`.

Before the first start, put your own IP into `caddy/lists/admin.caddy`. Otherwise the admin area will only open for the address from the example. Then:

```bash
docker compose up -d
./tests/check.sh
```

The site opens at `https://DOMAIN`. Finish the WordPress installer (site title, login, password) in the browser.

## Traffic filtering

Caddy reads the visitor's real IP from the `CF-Connecting-IP` header and the country from `CF-IPCountry`. It trusts these headers only because cloudflared is the one thing that can reach it.

Rules are evaluated top to bottom, and the first match wins:

1. `xmlrpc.php`: 403
2. PHP files under `wp-content/uploads`: 403
3. `/wp-login.php` and `/wp-admin/*` from any IP other than the one in `admin.caddy`: 403. `admin-ajax.php` is excluded because the front end uses it
4. IPs on the whitelist: pass through
5. IPs on the blacklist: 403
6. Countries on the blacklist: 403
7. Everything else: pass through

Example list entries:

```caddy
# whitelist.caddy
@wl_ip client_ip 203.0.113.0/24 192.0.2.10/32

# blacklist.caddy
@bl_ip client_ip 198.51.100.0/24
@bl_country header CF-IPCountry XX YY
```

Apply changes without a restart:

```bash
docker compose exec caddy caddy validate --config /etc/caddy/Caddyfile
docker compose exec caddy caddy reload --config /etc/caddy/Caddyfile
```

Every request gets a `decision` field in the JSON log: `allow:default`, `allow:whitelist`, `deny:blacklist_ip`, `deny:country`, `deny:admin`, `deny:xmlrpc` or `deny:uploads_php`. To see a summary:

```bash
docker compose logs --tail=500 caddy | grep -o '"decision":"[^"]*"' | sort | uniq -c
```

## WordPress

`DISALLOW_FILE_EDIT`, `WP_HOME` and `WP_SITEURL` are set in `wp-config.php` through environment variables. The same block makes WordPress honor `X-Forwarded-Proto` and `X-Real-IP`. Without it, WordPress would treat every request as plain HTTP coming from the Caddy container.

WP-CLI is not part of the image. To use it:

```bash
docker compose exec -u www-data wordpress sh -c \
  'curl -sSLo /tmp/wp.phar https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar'
wp() { docker compose exec -T -u www-data -e WP_CLI_CACHE_DIR=/tmp/wp-cli-cache wordpress php /tmp/wp.phar --path=/var/www/html "$@"; }

wp core update
wp plugin update --all
wp core verify-checksums
```

`/tmp/wp.phar` disappears when the container is recreated, so run the download again afterwards.

Security plugins: WP 2FA (mandatory two-factor authentication for administrators) and Limit Login Attempts Reloaded. A Cloudflare Rate Limiting rule on `/wp-login.php` adds a second layer.

### Bricks Builder

Bricks is a paid theme, so it isn't in the repository and `*.zip` is in `.gitignore`. To install it, go to Appearance, Themes, Upload Theme, then enter the license key in the Bricks settings. Take a backup first and test the editor on a throwaway page.

## Backups

`scripts/backup.sh` creates a folder `backups/YYYY-MM-DD_HHMM` with three files:

- `db.sql.gz`: a dump of all MariaDB databases
- `wp_data.tar.gz`: the WordPress volume (themes, plugins, uploads, `wp-config.php`)
- `config.tar.gz`: `.env`, `docker-compose.yml` and the `caddy` directory

If `~/.restic-pass` exists, the folder is also sent to an encrypted restic repository on Google Drive, which keeps 7 daily and 4 weekly snapshots. Local folders older than 14 days are deleted.

First-time setup:

```bash
openssl rand -base64 32 > ~/.restic-pass && chmod 600 ~/.restic-pass
rclone config   # create a remote named gdrive
RESTIC_REPOSITORY=rclone:gdrive:cloakit-backups RESTIC_PASSWORD_FILE=$HOME/.restic-pass restic init
```

Store the password from `~/.restic-pass` somewhere else too, for example in a password manager. Without it the cloud copies can't be opened.

Daily schedule with systemd:

```bash
systemctl --user enable --now cloakit-backup.timer
systemctl --user list-timers | grep cloakit
```

The units live in `~/.config/systemd/user/`. The service runs `scripts/backup.sh`, and the timer uses `OnCalendar=daily` with `Persistent=true`. To keep the timer running without an open login session, run `sudo loginctl enable-linger $USER`.

## Restore

`restore.sh` replaces the contents of the WordPress volume and overwrites the database. Don't run it on a live site you want to keep.

**From a local folder:**

```bash
./scripts/restore.sh backups/2026-12-15_1734
```

**On a new machine:**

```bash
git clone https://github.com/12Viskas12/cloakit-wp-infra && cd cloakit-wp-infra

export RESTIC_REPOSITORY=rclone:gdrive:cloakit-backups
export RESTIC_PASSWORD_FILE=$HOME/.restic-pass
restic snapshots
restic restore latest --target /tmp/restore

# the path inside the snapshot mirrors the old machine's path, so find the dump
D=$(dirname "$(find /tmp/restore -name db.sql.gz)")
tar xzf "$D/config.tar.gz" .env
mkdir -p backups && cp -r "$D" backups/
./scripts/restore.sh "backups/$(basename "$D")"
./tests/check.sh
```

`restore.sh` only accepts a path relative to the repository root, which is why the folder is copied into `backups/`.

The script starts the database, loads the dump, wipes and refills the WordPress volume, then starts all services. The tunnel token comes from the `.env` inside `config.tar.gz`.

## Checks

```bash
./tests/check.sh
```

The script confirms that no port is published, the site returns 200, `xmlrpc.php` is blocked, ports 80 and 3306 on the host are closed, and the country and IP filters return the expected codes. It ends with a summary of Caddy's decisions.

Run it again after a reboot. Every container has `restart: unless-stopped`, but Docker itself has to start on boot (`sudo systemctl enable docker`).

## Known issues

- Google Drive quota. The shared rclone client ID sometimes returns 403 `rateLimitExceeded`. Restic retries and the snapshot is saved, but the backup runs slower. Your own `client_id` in `rclone config` fixes it.
- Dynamic IP. If your provider changes your address, `/wp-admin` stops opening. Edit `caddy/lists/admin.caddy` on the server and reload Caddy.
- Volume names (`cloakit-wp-infra_db_data`, `cloakit-wp-infra_wp_data`) are set explicitly and used by the scripts, so renaming the project folder doesn't orphan the data.
- The WordPress, Caddy and MariaDB images are pinned only to a major version or tag (`wordpress:php8.3-apache`, `caddy:2`, `mariadb:11`). Update them by hand after taking a backup.
