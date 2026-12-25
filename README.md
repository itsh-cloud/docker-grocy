# grocy

[![CI](https://github.com/itsh-cloud/docker-grocy/actions/workflows/ci.yaml/badge.svg)](https://github.com/itsh-cloud/docker-grocy/actions/workflows/ci.yaml)
[![License](https://img.shields.io/github/license/itsh-cloud/docker-grocy)](LICENSE)

Container image for [grocy](https://grocy.info), the self-hosted groceries and household manager. The linuxserver/grocy image is deprecated. To move your data from it, see [Coming from linuxserver/grocy](#coming-from-linuxservergrocy).

- For amd64 and arm64
- Runs without root and with a read-only root filesystem
- Saves the database before a new grocy version changes it
- Rebuilt every night and published when Debian has updates
- Not published while Trivy reports a high or critical vulnerability with a fix in the Debian packages

This is a community image. It is not made by the grocy project.

## Quick start

Save this as `compose.yaml`:

```yaml
services:
  grocy:
    image: ghcr.io/itsh-cloud/grocy:latest
    restart: unless-stopped
    ports:
      - "8080:8080"
    environment:
      TZ: Europe/Berlin
      GROCY_CURRENCY: EUR
    volumes:
      - grocy:/data
    mem_limit: 1g
    read_only: true
    tmpfs:
      - /tmp

volumes:
  grocy:
```

Run `docker compose up -d` and open <http://localhost:8080>. The first login is `admin` with the password `admin`. Change it right away.

## Tags

| Tag | Moves to |
|-----|----------|
| `latest` | every new grocy version and every rebuild |
| `4.8` | new 4.8.x versions and their rebuilds |
| `4.8.1` | rebuilds of this version with Debian and PHP updates |

## Settings

The `Setting(...)` lines in grocy's [config-dist.php](https://github.com/grocy/grocy/blob/release/config-dist.php) can be changed in two ways:

- **Environment variable**: the name of the setting with `GROCY_` in front, for example `GROCY_CURRENCY=EUR` or `GROCY_FEATURE_FLAG_RECIPES=false`.
- **`/data/config.php`**: a line such as `Setting('CURRENCY', 'EUR');` below `<?php`. The container creates the file on the first start and never changes it afterwards.

The environment variable wins if a setting is in both. `DefaultUserSetting(...)` lines and settings that hold a list in brackets work only in `config.php`. `TZ` sets the time zone.

## Data

Everything that has to survive is in `/data`: the database `grocy.db`, `config.php`, uploaded files in `storage` and plugins in `plugins`.

The container runs as `www-data` (uid 33). A new named volume is writable for every user, so it needs no preparation. To use a folder on the host, set `user:` to the owner of that folder:

```yaml
    user: "1000:1000"
    volumes:
      - ./grocy:/data
```

Create the folder before the first start, otherwise Docker creates it for root and the container stops with a message that `/data` is not writable.

## Upgrades and backups

Pull the new image and start it:

```bash
docker compose pull
docker compose up -d
```

If the image has a different grocy version, the container first saves the database to `/data/backups/grocy-<old version>.db`, then updates it. If that file already exists, the new backup gets the UTC time in its name, for example `grocy-4.8.1-20270115T093000Z.db`. An older grocy does not start on the database of a newer one.

These backups hold only the database. The container never replaces or deletes them, so remove old ones by hand when you no longer need them. For a full backup, stop the container and copy all of `/data`.

If the backup fails, grocy does not start and the database stays as it was. If the update of the database fails, grocy does not start either, and the message in `docker compose logs grocy` names the backup that was made before the update. Every restart tries the update again. To use grocy in the meantime, go back to the earlier version with the steps below. Changing only the image is not enough, because the older version refuses a database that the upgrade has already changed.

## Going back to an earlier version

The example goes back to 4.8.1. Everything entered since the backup is lost.

If the first start after moving from linuxserver/grocy failed, start the old container again instead. Its data was not changed, and the backup `grocy-unknown.db` does not say which version it needs.

1. Find the backup. After a failed upgrade, take the one that the message names. Otherwise list them and take the newest one with the version you want in its name:

   ```bash
   docker compose run --rm grocy ls -l /data/backups
   ```

2. Run `docker compose down`.
3. Set the image to the version in the name of the backup, here `ghcr.io/itsh-cloud/grocy:4.8.1`.
4. Put the backup in place. Change the file name and the version to match yours:

   ```bash
   docker compose run --rm grocy sh -c '
     rm -f /data/grocy.db-journal /data/.image-grocy-upgrade &&
     cp /data/backups/grocy-4.8.1.db /data/grocy.db &&
     echo 4.8.1 >/data/.image-grocy-version'
   ```

5. Run `docker compose up -d`. If grocy refuses this database too, repeat the steps with the next older backup.

## Coming from linuxserver/grocy

What is different:

| | linuxserver/grocy | this image |
|---|---|---|
| Port | 80 | 8080 |
| Data | `/config/data` | `/data` |
| User | `PUID` and `PGID` | `user:` in Compose |

`GROCY_*` variables and `TZ` work as before. The nginx and PHP files in `/config` have no use here.

1. Stop the old container. Keep its `/config` folder until you are happy with the new one.
2. Write the `compose.yaml` from the [quick start](#quick-start). Do not start it yet. If you already did, run `docker compose down`. Check two variables under `environment`:
   - Leave out `GROCY_CURRENCY` if your old `config.php` sets the currency, because the variable would win.
   - If your old grocy was 4.6 or older, add `GROCY_AUTH_CLASS: Grocy\Middleware\Auth\DefaultAuthMiddleware`. grocy 4.7 renamed the login classes, and the container does not start with the old name in `config.php`. If you log in through a reverse proxy or LDAP, replace `DefaultAuthMiddleware` with `ReverseProxyAuthMiddleware` or `LdapAuthMiddleware`.
3. Copy the data and set its owner. This replaces what is already in the new volume. Replace `/path/to/config` with the folder or volume that was mounted at `/config`:

   ```bash
   docker compose run --rm --user 0 -v /path/to/config:/old:ro grocy sh -c '
     rm -f /data/grocy.db-journal /data/.image-grocy-* &&
     cp -a /old/data/. /data/ &&
     chown -R www-data:www-data /data'
   ```

   If you set `user:`, use the same numbers in `chown`, for example `1000:1000`.
4. Run `docker compose up -d`.
5. If a reverse proxy sits in front of grocy, point it to port 8080.

On the first start the container saves your old database to `/data/backups/grocy-unknown.db`, because it cannot know which version it came from. The old `/config` is not changed, so the way back is to start the old container again.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Report vulnerabilities as described in [SECURITY.md](SECURITY.md). Problems with grocy itself belong in the [grocy project](https://github.com/grocy/grocy/issues).

## License

The files in this repository are under the [Apache License 2.0](LICENSE). grocy itself is under the [MIT License](https://github.com/grocy/grocy/blob/release/LICENSE.md).
