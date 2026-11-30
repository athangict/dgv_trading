# Deploying DGV Trading on Dokploy

CI/CD runs entirely inside Dokploy: Dokploy watches this GitHub repo, and on
every push to `main` it pulls the code, builds the `Dockerfile` on the server
and redeploys. There is no GitHub Actions workflow and no external registry.

```
git push main ──► Dokploy (Auto Deploy) ──► docker compose build + up
                                              │
                    Traefik (HTTPS, domain) ──► app (PHP 8.0 + Apache)
                                              ├─ volumes: uploads (3)
                                              └─ Dokploy MariaDB service ──► scheduled backups
```

| File | Purpose |
|---|---|
| `Dockerfile` | Image used both locally and in production |
| `docker-compose.yml` | **Local only** (your Mac): app + its own MariaDB, ports 80/8081/3308. **Never use on the server.** |
| `docker-compose.dev.yml` | **Dokploy development** environment (branch `develop`): app only, errors shown on screen |
| `docker-compose.prod.yml` | **Dokploy production** environment (branch `main`): app only, errors hidden |
| `docker/config/zz-docker.local.php` | Deployment config overrides, copied into the image (see below) |
| `docker/db-init.sh` | Local only: loads the dump into the local MariaDB |

> **Dokploy's default Compose Path is `./docker-compose.yml` (the local file).**
> Always change it: development → `./docker-compose.dev.yml`,
> production → `./docker-compose.prod.yml`. With the local file, the deploy
> fails on port 80 ("port is already allocated") and starts an extra,
> internet-exposed database.
>
> In the development environment, don't set `APP_ENV` (or set it to
> `development`); `APP_ENV=production` there would hide errors.

### Running locally

The database dump is **not in git** because it contains client data. Get it from
the team (securely, not by email or chat), save it as `data/updated-db.sql`, then:

```bash
docker compose up -d --build
```

The first start imports the dump into the local MariaDB. To re-import after
replacing the file: `docker compose down -v && docker compose up -d`
(`-v` also clears the local upload volumes).
Only one local stack can use port 80: stop `dgv-mining` first
(`docker compose stop` in its folder). The SSO sign-in needs the second address.
App: `http://localhost:8081/` or `http://localhost/trading/public/`.

> **Back up `.env` and `data/*.sql` outside the repo before switching to or
> merging into a branch that still tracks them (e.g. `main`).** Git can
> overwrite or delete the local copies.

Use `updated-db.sql` (27 Nov 2026, MariaDB 10.11, 307 tables). The other dumps
(`trading.sql`, `data/trading.sql`, `data/temp.sql`) are older or partial, and
none of them has the `sys_users.uuid` column that SSO login needs.

### Application code is not modified

All production fixes live in deployment files. No file under `module/`,
`config/` or `public/` is edited in git:

| Problem in the app | Deployment-level fix |
|---|---|
| `config/autoload/local.php` builds the DSN with `hostname=`, which PDO ignores, so the DB can't be reached in another container | `zz-docker.local.php` (loaded last by Laminas) sets the same DSN with `host=` |
| `public/index.php` forces `display_errors=1`, and modules set `display_exceptions=true`: visitors see stack traces, paths and SQL | Apache `php_admin_flag display_errors ${PHP_DISPLAY_ERRORS}` (which `ini_set` can't override) plus `display_exceptions=false` in `zz-docker.local.php` when `APP_ENV=production` |
| Controllers' `init()` keeps running after redirecting to login, which prints warnings and breaks the redirect | `output_buffering=4096` in the image's PHP settings (same as XAMPP/MAMP) |
| Code needs PHP 8.0, but `composer.json` says `^7.3` and lists setup-only packages that block PHP 8 | Adjusted only inside the Docker build; `composer.json` in git is unchanged |

The only non-deployment file touched is `.env` (local config, not code): the
line `/*CREATE USER TO SSO*/` became `# CREATE USER TO SSO`, because Docker
Compose can't parse it. The app ignored that line before and still ignores it.

---

## 1. Database (shared `dheyma-db` MariaDB service)

All Dheyma apps share one MariaDB 10.11 server per environment, with one
database and one user per app. Don't create a second server for this app.

1. Open a root MariaDB shell in the existing `dheyma-db` service and run:
   ```sql
   CREATE DATABASE monal_trading CHARACTER SET utf8mb4 COLLATE utf8mb4_general_ci;
   CREATE USER 'dgv_trading_app'@'%' IDENTIFIED BY '<strong password>';
   GRANT ALL PRIVILEGES ON monal_trading.* TO 'dgv_trading_app'@'%';
   ```
   These become `DB_NAME`, `DB_USER` and `DB_PASS`. `DB_HOST` is the service's
   **Internal Host**.
2. Import `updated-db.sql` **once, into the new empty database**, as root. The
   dump contains `DROP TABLE IF EXISTS` and selects `monal_trading` itself, so
   re-running it replaces all data in that database.
   ```bash
   docker exec -i <db-container> sh -c 'mariadb -uroot -p"$MARIADB_ROOT_PASSWORD"' < updated-db.sql
   ```
   If that variable isn't set in the container, use `mariadb -uroot -p`
   interactively instead.
3. If you opened an external port for the import, close it afterwards.

Don't use `docker/db-init.sh` here: it is a local-only helper.

## 2. App (Compose service)

1. **Create Service → Compose**
   - Provider: **GitHub**. Install the Dokploy GitHub App on the `athangict` org once.
   - Repository `dgv_trading`, branch `main`
   - Compose path: `./docker-compose.prod.yml` (production) or
     `./docker-compose.dev.yml` (development, branch `develop`)
   - **Auto Deploy: ON**. This is the CI/CD: every push to `main` redeploys.
2. **Environment** tab: paste the values below. Never commit them.
   ```env
   DB_HOST=<internal host from step 1>
   DB_PORT=3306
   DB_NAME=monal_trading
   DB_USER=<db user>
   DB_PASS=<db password>

   # Do not change APP_NAME, ERP_TAG or APL_CLIENT while STATIC_SALT is empty:
   # the password salt is built from them, so existing passwords would stop working.
   APP_NAME=MONAL
   ERP_TAG=ERP
   APL_CLIENT=BTN
   # Production: 12+ characters with upper, lower, number and symbol, or the app will not start.
   INITIAL_DEFAULT_PASSWORD=<strong value>
   # STATIC_SALT / LEGACY_STATIC_SALT: keep EXACTLY the values production uses
   # today, or existing passwords stop working.

   SSO_ENABLED=true
   SSO_CLIENT_ID=dgv_trading
   SSO_CLIENT_SECRET=<rotated secret>
   SSO_REDIRECT_URI=https://<domain>/auth/callback
   SSO_OPENID_CONFIGURATION_URI=...
   SSO_AUTHORIZATION_ENDPOINT=...
   SSO_TOKEN_ENDPOINT=...
   SSO_USERINFO_ENDPOINT=...
   SSO_JWKS_URI=...
   SSO_LOGOUT_URI=...
   SSO_VALID_ISSUERS=...
   SSO_LOGOUT_ENDPOINT=...
   SSO_POST_LOGOUT_REDIRECT_URI=...
   SSO_USER_CREATE_ENDPOINT=...
   SSO_USER_API_KEY=<rotated key>
   SSO_USER_API_KEY_HEADER=...
   SSO_ALLOW_CLIENT_CREDENTIALS_FOR_USER_CREATE=false
   ```
   `APP_ENV=production` and `PHP_DISPLAY_ERRORS=Off` are fixed in the compose
   file. They hide PHP errors and stack traces from visitors; errors go to the
   container log instead.
   The deploy fails fast if `DB_HOST`, `DB_USER`, `DB_PASS` or
   `INITIAL_DEFAULT_PASSWORD` is missing.
3. **Domains** tab: add the domain → service `app`, port `80`, HTTPS with Let's Encrypt.
4. Register `https://<domain>/auth/callback` as a redirect URI for the
   `dgv_trading` client on sso.athang.com.
5. **Deploy.** The container reports `healthy` once `/auth/login` answers
   (that check exercises PHP, the config and the database).

### If something doesn't work (seen with dgv_mining)

- **404 on the domain:** the container must be *healthy* (check the `DB_*`
  values), and a new or changed domain only applies after **Deploy**, not Reload.
- **No SSO button:** set `SSO_ENABLED=true` in the **service's** Environment tab
  (not the project's), only once (the last duplicate wins), then **Deploy**.
  `docker-compose.dev.yml` keeps SSO off by default.
- **SSO returns to a missing page:** on Dokploy the redirect URI is
  `https://<domain>/auth/callback`, without `/trading/public`. It must match the
  URI registered for the `dgv_trading` client.

## 3. Uploaded files (local disk, no S3)

The app keeps files on disk. In production they live in three Docker volumes
that survive every redeploy:

| Volume | Path in container | Contents |
|---|---|---|
| `uploads_private` | `/var/www/data/uploads` | Documents (pdf, docx, xlsx, dwg, …) |
| `uploads_public` | `/var/www/public/upload` | Public images |
| `uploads_photos` | `/var/www/public/uploads` | Employee photos |

Dokploy prefixes the names with the compose app name (e.g. `<app>_uploads_private`).
List them on the server with `docker volume ls | grep uploads`.

**Moving the client's existing files in** (once, from the server shell):
```bash
docker run --rm -v <app>_uploads_private:/dst -v /path/to/old/data/uploads:/src:ro \
  alpine sh -c 'cp -a /src/. /dst/ && chown -R 33:33 /dst'
# repeat for public/upload -> <app>_uploads_public and public/uploads -> <app>_uploads_photos
```
(`33` is `www-data` in the image.)

## 4. Backups (keep at least one copy off this server)

The app doesn't use S3. A backup *destination*, though, should be on a
different machine than the app: if the server dies, backups stored on it go
with it.

1. **Destination:** Dokploy → Settings → **S3 Destinations**. "S3" is only the
   storage protocol here; AWS isn't required. Cheap options: Backblaze B2,
   Cloudflare R2, Hetzner Object Storage, or MinIO on another client machine.
2. **Database:** MariaDB service → **Backups** → daily schedule to that destination.
3. **Files:** Compose service → **Volume Backups** for the three `uploads_*`
   volumes, on the same schedule as the DB so files and DB rows stay consistent.
   If the client's Dokploy version has no volume backups, use a nightly
   `restic`/`rsync` cron job on the server that copies those volumes to
   another server or a Hetzner Storage Box.
4. **Test a restore** on a staging copy before go-live, and periodically after.

## 5. Day-to-day

- **Deploy:** merge/push to `main`. Dokploy builds and redeploys automatically.
  Watch progress in the service's **Deployments** tab.
- **Manual deploy:** press **Deploy** in Dokploy.
- **Roll back:** `git revert <bad commit>` and push. Dokploy redeploys the
  previous code. Uploads and the database are not touched by deploys.
- **Logs:** service → **Logs** (PHP errors are logged there in production).

## Not production-ready yet / follow-ups

- **Database triggers are missing.** `updated-db.sql` has 0 triggers; the
  2024 dump (`data/trading.sql`) has 33. Ask the client whether the live
  database has triggers, and if so get an export that includes them. Don't copy
  the 2024 triggers in without the developers' review: the schema has changed.
- **Secrets and client data are in git history.** `.env` and four database dumps
  are in the first commit on `main`, already on GitHub. Untracking doesn't remove
  them. Rotate `SSO_CLIENT_SECRET` and `SSO_USER_API_KEY` (the API key is the
  same one dgv_mining uses, so update both apps together), and decide with the
  team whether to clean the history.
- **Login resets passwords.** In `AuthController::loginAction()`, any login
  attempt, even with a wrong password, for an account with `logins = 0` resets
  that account to `INITIAL_DEFAULT_PASSWORD`. Use a strong, private value and
  ask the developers to review this before go-live.
- **No `composer.lock`:** each build resolves dependency versions fresh. Commit
  a lock file for repeatable builds.
- **`vendor/` and `remove/` are still tracked.** The image uses neither: it
  rebuilds `vendor/`, and no references to `remove/` were found in the app
  code. The developers should decide whether to delete them.
- **For the development team** (not changed here):
  - `config/autoload/local.php`: DSN uses `hostname=` (should be `host=`).
  - Controllers' `init()` doesn't `return` after redirecting to login.
  - `public/index.php` hard-codes `display_errors=1`.
  - `composer.json` says `"php": "^7.3"`, but the code needs PHP 8.0.
  - PHP syntax errors in `module/Accounts/view/accounts/party-adjustment/`:
    `getsalesmemo.phtml` (line 42) and `editpartyadjustment.phtml` (line 153).
  - Pages that return HTTP 500 (66 of 74 index pages load; 1 is a normal redirect):
    - `/hreport`, `/notesheet`, `/travel`: the `index.phtml` view doesn't exist.
    - `/ft`, `/estate`: call `getServiceLocator()`, which Laminas 3 removed.
    - `/in`: `Store\Controller\IndexController` is missing
      `use` for `ContainerInterface`.
    - `/inissue`: a service name is malformed (the error shows `serroleTable`).
  - Unknown URLs: `navbar-side.phtml` line 8 calls `getMatchedRouteName()` on
    null, so they crash instead of showing a clean 404 page when logged in.
