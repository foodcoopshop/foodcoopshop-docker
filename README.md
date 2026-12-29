# FoodCoopShop production ready Docker config
This repo provides a starting point for your production ready FoodCoopShop via Docker Compose. It's providing five services:
- `foodcoopshop-nginx`: covering the webserver via original Nginx image based on Alpine Linux. It serves and caches static content and forwards PHP related requests to the subsequent listed app service.
- `foodcoopshop-app`: holding the main application FoodCoopShop via an Alpine based image providing PHP 8.5 and FPM.
- `foodcoopshop-db`: covering the database based on the official mysql image, pinned to the 8.4 LTS major version (see the comment in `docker-compose.yml` before changing it).
- `foodcoopshop-cron`: taking care of cron jobs by utilizing app service image and implementing FoodCoopShop [cronjob requirements](https://foodcoopshop.github.io/dev/cronjobs).
- `foodcoopshop-backup`: offering backup service as well as the option to restore from created backups.

All services run in the same Docker network `proxy`. And ideally you front this with a reverse proxy (e.g. caddy) which takes care of TLS certificates.

The image versions are pinned in a `.env` file next to `docker-compose.yml` (the single source of truth): `FCS_VERSION` selects the FoodCoopShop release that is built into the app image (used by `app` and `cron`, tagged `foodcoopshop:<FCS_VERSION>`), `BACKUP_VERSION` is the own version of the backup image (tagged `foodcoopshop-backup:<BACKUP_VERSION>`). Docker Compose aborts with a clear message if one of them is missing.

## ⚙️ Setup
To get your FoodCoopShop instance running follow these steps:
1) Create the docker network via `docker network create proxy`.
1) Create your `.env` from the template via `cp .env.example .env` and set `FCS_VERSION` to the [FoodCoopShop release](https://github.com/foodcoopshop/foodcoopshop/releases) you want to run. Keep `BACKUP_VERSION` as shipped unless you change the backup files (rules in `.env.example`). The real `.env` is git-ignored.
1) Overwrite the config files `credentials.php` and `custom_config.php` in folder `config` with your values, following [official docs](https://foodcoopshop.github.io/dev/installation-guide#configuration). All placeholders are written UPPERCASE. Use the same database host, name and user as for the `YOURDB*` placeholders in `docker-compose.yml` (services `app`, `db` and `backup`).
   > **Note:** Set `App.fullBaseUrl` in `custom_config.php` to the public URL of your shop (e.g. `https://shop.example.com`) **before** initializing the database. The migrations run on the command line, where no HTTP host is available, and build absolute links from this value.
1) Set up the Docker secret values in folder `secrets`. For each `*.txt.example` template create the real file by dropping the `.example` suffix (e.g. `cp secrets/mysql_rootpass.txt.example secrets/mysql_rootpass.txt`) and fill in your value. This includes the CakePHP cookie key and salt as well as database and mail credentials. The real `*.txt` files are git-ignored, so your secrets never get committed. The `app`, `cron` and `backup` containers refuse to start if a required secret is missing, empty or still a placeholder; the log names the affected secret (never its value).
1) Build the `app` service via `docker compose -f docker-compose.yml build --pull foodcoopshop-app` and start it via `docker compose -f docker-compose.yml up -d foodcoopshop-app`. The `db` service image is considered automatically as it is declared as a dependency.
1) Initialize your database (the `db` service), following [official docs](https://foodcoopshop.github.io/dev/installation-guide#database-setup) via `docker compose -f docker-compose.yml exec -it -u application foodcoopshop-app bash devtools/installation/init-database.sh de_DE` (other locales: call the script without an argument to list them). Add the taxes for your country if needed, e.g. via `docker compose -f docker-compose.yml exec -it -u application foodcoopshop-app bash ./bin/cake seeds run AddTaxesGermanySeed` (or `AddTaxesAustriaSeed`).
   > **Note:** Run these commands as user `application` (`-u application`), so that the files they create in the writable directories (e.g. logs, uploaded block images) stay writable for the app. The release code itself is owned by `root`, therefore the warning that `schema-dump-default.lock` cannot be written is expected and harmless.
1) Make the `cron` service entrypoint script executable (as it's the only one which is not covered via Dockerfiles) via `chmod +x entrypoints/foodcoopshop-cron.sh` and initialize the service via `docker compose -f docker-compose.yml up -d foodcoopshop-cron`.
1) Build the `backup` service image and start the container via `docker compose -f docker-compose.yml build foodcoopshop-backup` and `docker compose -f docker-compose.yml up -d foodcoopshop-backup`.
1) Start the `nginx` service via `docker compose -f docker-compose.yml up -d foodcoopshop-nginx`.
1) Follow further [official docs](https://foodcoopshop.github.io/dev/installation-guide#setup-security-keys) (security keys, super admin).

## 🔧 Changing configuration files
`config/nginx.conf`, `config/custom_config.php`, `config/credentials.php` and the cron entrypoint script are bind-mounted as single files. Editors and `git pull` usually replace a changed file instead of overwriting it in place, and a running container keeps seeing the old version in that case. A reload inside the container (e.g. `nginx -s reload`) is therefore not enough: restart the affected service(s), e.g. `docker compose -f docker-compose.yml restart foodcoopshop-nginx` or, for the PHP config, `docker compose -f docker-compose.yml restart foodcoopshop-app foodcoopshop-cron`.

## 💾 Backups
The `backup` service automatically follows a son/father/grandfather backup principle, backing up last 7 days, last four weeks (one backup at the end of each week) and last 12 months (one backup each month). It stores created archives under `/var/backups/foodcoopshop-backup/` in respective subfolders (mounted as `/backups` inside the container). Besides automatic backups you can also trigger a manual one via `docker exec -it foodcoopshop-backup sh /backup-script.sh`; it is stored in the subfolder `manual` and never rotated.

Backups contain all member data and are therefore readable for `root` only (files `600`, directories `700`). A tool that copies them off the host has to read them as `root`. Archives get their final name only once they are complete and verified; ignore hidden `.*.part` files, they belong to a running or interrupted backup. All times, including those in the file names, are UTC.

> **Note:** The backup and restore scripts read the database connection from the `DB_HOST`, `DB_NAME` and `DB_USER` environment variables of the `foodcoopshop-backup` service (see `docker-compose.yml`). Set these to the same values as your `foodcoopshop-app` / database configuration before running a backup or restore.

## 🔄 Restore
When you want to restore based on a given backup you first need to grant write permission to the volumes which provide access to bind-mounted directories `files_private` and `webroot/files` (as this is not required for backups it's not activated per default):
- Shutdown the service first: `docker compose -f docker-compose.yml down foodcoopshop-backup`.
- Comment out the according `:ro` suffixed volumes and remove comments from versions without the suffix.
- Start the service again: `docker compose -f docker-compose.yml up -d foodcoopshop-backup`.

The backups are available inside the container under `/backups/<daily|weekly|monthly|manual>/`. Verify the selected backup first – this checks the integrity of both archives, the database connection and whether the dump can be imported, and changes nothing:
`docker exec -it foodcoopshop-backup sh /restore-script.sh --dry-run /backups/daily/db_<TIMESTAMP>.sql.zst /backups/daily/files_<TIMESTAMP>.tar.zst`

Then run the same command without `--dry-run`. After a confirmation the script restores the database first and the files only if the database import succeeded. Restart the app afterwards via `docker compose -f docker-compose.yml restart foodcoopshop-app`, check the logs and test if everything works. Finally switch the volumes back to their `:ro` versions and start the service again via `docker compose -f docker-compose.yml up -d foodcoopshop-backup`.

## 🆕 Update of FoodCoopShop
When a new release of FoodCoopShop is published, check its release notes for additional steps and proceed as follows. Ideally put your shop into maintenance mode at your reverse proxy for the duration of the update.
1) Create a manual backup (see Backups) and verify it via `--dry-run` (see Restore).
1) Set `FCS_VERSION` in `.env` to the new release.
1) Build the new image via `docker compose -f docker-compose.yml build --pull foodcoopshop-app` (`--pull` fetches the latest patched PHP 8.5 base image).
1) Stop the cron service, so that no jobs run against a partly migrated database: `docker compose -f docker-compose.yml stop foodcoopshop-cron`.
1) Start the app with the new image via `docker compose -f docker-compose.yml up -d foodcoopshop-app`. Its entrypoint copies the new release code into the shared volume (log line `[Update] Updated to release version …`), but it does **not** migrate the database.
1) Run the migrations (as user `application`, so that files created in the writable directories stay writable for the app; `--no-lock`, because the release code is owned by `root` and the optional schema dump lock file cannot be written there):
   - `docker compose -f docker-compose.yml exec -u application foodcoopshop-app bash bin/cake migrations migrate --no-lock`
   - `docker compose -f docker-compose.yml exec -u application foodcoopshop-app bash bin/cake migrations migrate -p Queue --no-lock`
1) Clear the caches (the release archive may ship caches from its build environment):
   - `docker compose -f docker-compose.yml exec -u application foodcoopshop-app bash bin/cake schema_cache clear`
   - `docker compose -f docker-compose.yml exec -u application foodcoopshop-app bash bin/cake cache clear_all`
1) Start the cron service with the new image via `docker compose -f docker-compose.yml up -d foodcoopshop-cron` and test your shop.

**Rollback:** The image of the previous release stays available under its own tag (`foodcoopshop:<previous version>`). Restore the database from the backup (see Restore), set `FCS_VERSION` back to the previous release, run `docker compose -f docker-compose.yml up -d foodcoopshop-app foodcoopshop-cron` (the entrypoint copies the previous release code back into the volume) and clear the caches as above. Remove old images only once the new release runs stable.

## 😎 Maintainer
[David Artmann](https://github.com/dartmann) maintains this repository.
