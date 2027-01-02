<h1>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/logo/dark.svg">
    <img src="docs/logo/light.svg" alt="Homeyard" height="80">
  </picture>
</h1>

A web dashboard for the Docker containers on a home server. Open your apps, install new ones from a store, and see what needs attention.

![The home screen, with the apps, and widgets for storage, the weather, CPU, memory and Pi-hole](docs/screenshots/home.webp)

Install apps from the store:

![The store, with a list of apps to install, and an update for one that is installed](docs/screenshots/store.webp)

Start, stop and restart containers, and read their logs. Homeyard starts and stops all containers of an app together, in the right order:

![The list of apps, with their status and what they use](docs/screenshots/manage.webp)

Each installed app has one page, with its updates, backups, logs and settings:

![The page of Immich, with an update to install, its containers and its backups](docs/screenshots/app.webp)

Open terminals in your containers, in one window with tabs and split view:

![Two containers next to each other in one tab](docs/screenshots/terminal.webp)

Terminals keep running when you reload or close the window, or lose the connection. You can open them on your other devices too. A terminal that isn't open anywhere ends after a day, or after a minute if nobody typed in it. Restarting Homeyard ends them all.

| Keys in this window | |
|---|---|
| Alt + Shift + K | Go to any container |
| Alt + Shift + D | Split, with another shell in the same container |
| Alt + Shift + ← or → | Previous or next tab |
| Alt + Shift + ↑ or ↓ | Previous or next terminal in a tab |

Pick a theme:

![The settings, with the themes to choose from](docs/screenshots/themes.webp)

## Install with Docker

There is no release yet. These commands build Homeyard from a copy of this repository:

```sh
git clone https://github.com/homeyardapp/homeyard
cd homeyard
sudo docker compose up --detach --build
```

[`compose.yaml`](compose.yaml) has the settings. Homeyard is then at [`localhost:5000`](http://localhost:5000).

On the first visit, you choose [the password](#login). Anyone who has it controls the server, so choose it before you let other machines in. Homeyard then asks who can open your apps, where your files live, and what to install first. You can skip each of these. By default, you can only open Homeyard from the server itself. To use it from another machine, make a tunnel with `ssh -L 5000:localhost:5000 your-server`, or change `BIND` and `PHX_HOST`. Without [HTTPS](#https), others on the network could read the password when you log in.

Homeyard uses the Docker of the server. Your apps run next to Homeyard, and keep running without it. The Docker socket gives Homeyard full control of the server. Homeyard can also see all folders, so that you can pick the ones an app may use. To share fewer, replace `/:/host` in `compose.yaml` with the folders that you want to share, at any path:

```yaml
- /mnt/tank/media:/media
```

`/:/host:rslave` also shows disks that are connected later. If Docker says that `/` is not a shared mount, leave out `:rslave`, and restart Homeyard after connecting a disk.

## Install without a container

This needs Linux with systemd, and [Docker](https://docs.docker.com/engine/install) with its Compose plugin. The commands below work once there is a release. Until then, [build one yourself](#development) and give its file to `install.sh`:

```sh
curl -fsSLO https://raw.githubusercontent.com/homeyardapp/homeyard/main/install.sh
sudo sh install.sh
```

Homeyard is then at [`localhost:5000`](http://localhost:5000), and starts with the server.

Homeyard and most of its apps run as one user, so they can all use the same files. The first time, the script asks which one:

  * `homeyard`, the default. The script makes this user if it doesn't exist, and the folder `/srv/homeyard` for the files. It also adds you to the group `homeyard`, so you can change them too. Log in again for that to work. To let another person do that, run `sudo usermod -aG homeyard alex`
  * You. Apps can then use the folders that you pick in your home folder

To choose without being asked, use `sudo sh install.sh --user homeyard`, or another name. Updates keep the user.

The user `homeyard` can't open your home folder, or change files elsewhere that only you can change. Move the files to `/srv/homeyard` and add that as a place when you pick a folder, or give the user access to a folder, such as on another disk:

```sh
sudo setfacl -R -m u:homeyard:rwX,d:u:homeyard:rwX /mnt/media
```

Here too, you can only open Homeyard from the server itself. To change that, edit these settings in `/etc/homeyard/homeyard.env`, and run `sudo systemctl restart homeyard`:

  * `BIND`: the address to listen on, `0.0.0.0` for all
  * `PHX_HOST`: the names and addresses that you open Homeyard with in the browser, separated by commas
  * `APPS_BIND`: the same as `BIND`, for the apps that you install. The settings of Homeyard can change it later

Homeyard keeps its data in `/var/lib/homeyard`, and its log is in `journalctl -u homeyard`. To remove it, run `sudo sh install.sh --uninstall`. The apps that you installed keep running. The script asks whether to delete the data and settings of Homeyard too, and keeps them by default. If you delete them, it also deletes the user `homeyard`, unless that still has files in `/srv/homeyard` or apps that run as it. It never deletes your files.

## Update Homeyard

Homeyard asks GitHub once a day whether there is a newer release. If there is, *Settings* gets a dot, and *About* shows what to run. Your apps keep running during an update, and terminals end.

With Docker, run this in the folder with your `compose.yaml`:

```sh
sudo docker compose pull
sudo docker compose up --detach
```

Until there is a release, or if you build Homeyard yourself, get the newest source instead:

```sh
git pull --autostash
sudo docker compose up --detach --build
```

Your settings and apps are in `/var/lib/homeyard`, so they stay. To choose when you get a new version, put its number in `compose.yaml`, such as `image: ghcr.io/homeyardapp/homeyard:0.1.0`.

Without a container, get the script again and run it. If the new version doesn't start, the script puts the previous one back:

```sh
curl -fsSLO https://raw.githubusercontent.com/homeyardapp/homeyard/main/install.sh
sudo sh install.sh
```

Homeyard doesn't make a backup of its own data. To be able to go back to an older version, stop Homeyard and copy `/var/lib/homeyard` before you update. The copy has passwords, so keep it private.

## Development

The [dev container](https://containers.dev) has all the tools that Homeyard needs. Open this folder in an editor that supports dev containers, such as VS Code, and pick "Reopen in Container". It has its own Docker, so it starts without any containers, and leaves those of your machine alone.

Without the dev container, you need Docker, Node.js, and the versions of Elixir and Erlang that are in the [`Dockerfile`](Dockerfile).

To start Homeyard:

  * Run `mix setup` to install the dependencies and set up the database. The dev container has already done this
  * Run `mix phx.server`, or `iex -S mix phx.server` to also get a shell

Homeyard is then at [`localhost:5000`](http://localhost:5000).

To see the first visit again, stop Homeyard and run `mix dev.reset`. It sets your database and apps aside, and `mix dev.reset --restore` puts them back.

To release a version, change the version in `mix.exs`, and push a tag with the same version, such as `v0.1.0`. GitHub then tests, builds and publishes it. To install a build of your own, run `MIX_ENV=prod mix do assets.deploy + release` and give the `.tar.gz` file in `_build/prod` to `install.sh`.

## Database

Homeyard keeps your settings, such as the theme, in a SQLite database. It reads the containers from Docker. Installed apps are [folders](#app-store). Development uses `data/homeyard_dev.db`. In production, set `DATABASE_PATH` to a file outside the release directory, such as `/var/lib/homeyard/homeyard.db`.

## Themes

Each folder in `priv/themes` is a theme, with a `theme.yml` and a wallpaper. To make one, copy a folder, and change its name and the `id`. A theme can't have CSS, only these values:

  * `mode`: `dark` or `light`, for scroll bars and other parts that the browser draws
  * `corners`: `round`, `soft` or `square`
  * `wallpaper`: a jpg, png or webp. It is blurred on every page but the home screen
  * `colors`: all of those in `priv/themes/dusk/theme.yml`, as `"#0a1420"`. The quotes are needed

The tests check that the text of every theme is readable. In pages, use the colors of the theme, such as `text-ink` and `bg-surface`. Don't use fixed ones like `text-white`. The colors are in `assets/tailwind.config.js`.

## Widgets

The home screen consists of widgets. Its Edit button lets you move, remove and add them. You can also change the order of apps there, and hide them. Hidden apps are still under Manage, and in "Needs attention" when something is wrong.

The widgets that are part of Homeyard are modules in `lib/homeyard_web/widgets`. Add a new one to the list of `HomeyardWeb.Widget` too, and to the default layout of `Homeyard.Home`.

The other widgets show data from an app or a service. You add them with "New widget". Each has a folder in `priv/widgets` with a `widget.yml`. To make one, copy a folder, and change its name and the `id`. The file has:

  * `size`: `small` or `wide`
  * `apps`: the ids of the apps that it is for, such as `[immich]`. Their pages offer it once they are installed. Leave it out for a service that isn't an app
  * `settings`: what to ask for. The `type` is `text`, `number`, `url`, `secret` or `choice`, which also has `options`
  * `fetch`: the `url` that answers with JSON, optionally with `headers` or `basic_auth`, and how often to ask with `every`, such as `5m`. Settings are used as `{id}`
  * `show`: what to take out of the answer. The `value` is where it is, such as `current.temperature`, or `items.0.name` in a list. Instead of only a path, a value can have `path`, `format` (`bytes`), `decimals`, `before`, `after`, and `names` for texts in place of values. The `type` is one of these, which can all have a `label`, and a `detail` that is another value:
    * `number`: only the value, which can also be a text
    * `progress`: a bar, with the `max` as a value or a number
    * `graph`: a line below the value. The `history` is where its numbers are. Without it, Homeyard remembers the values while a page is open. With `from: lowest`, the graph doesn't start at zero
    * `list`: up to `limit` rows, 5 by default, from the list at `items`. The `value` and `detail` of a row start at its item. `@item` is the item itself, and `@key` and `@value` are for items such as `{"example.com": 12}`. The text in `empty` is for a list without items

For a service that needs more than one request, such as a login first, add a `script.lua` next to it, with `script: script.lua` under `fetch`. The `url` is then only the server, and `headers` and `basic_auth` are left to the script. It returns the data that `show` uses. See `priv/widgets/pi-hole` for an example. A script has the usual functions of [Lua](https://www.lua.org/manual/5.3/), without files and commands, and:

  * `settings`, such as `settings.password`. Those with `optional: true` can be empty texts
  * `http.get(path, options)`, `http.post` and `http.delete`. The path starts with `/`. The options can have `headers`, and `json` to send. The result has `status`, `headers`, `body` and `json`
  * `http.encode(text)`, to use a text in a path
  * `error("...")` to stop, with a text that is shown to the user, and `print`, which writes to the debug log

A script can make 10 requests, and is stopped after 10 seconds or when it uses too much memory.

The `url` starts with a server, or with a setting of type `url`. Homeyard only contacts that server, shows it before the widget is added, and doesn't follow redirects. Homeyard stores the settings in its database, and doesn't encrypt the passwords. Keep that file private.

The weather comes from [Open-Meteo](https://open-meteo.com), which is free for non-commercial use.

## App store

The apps in the store are in the [homeyard-catalog](https://github.com/homeyardapp/homeyard-catalog) repository, which says how to add one. Homeyard downloads it when it starts for the first time, so the store needs internet then. After that, it looks for changes once a day, and when you choose *Check for updates* at the bottom of the store. Apps can therefore change without a new version of Homeyard. Homeyard keeps the last download for when there is no connection. To work on an app, start Homeyard with `CATALOG_PATH` set to your copy of that repository.

With Claude Code, `/add-app paperless-ngx` makes the definition of an app, or updates it, in a copy of that repository in `../homeyard-catalog`. It looks up the official Compose file, tries the app with Docker, and takes screenshots. Look at the result before you merge it.

When you install an app, its page in the store asks for the variables in its Compose file. Once it is installed, everything of the app is on its page in Manage: updates, backups, logs, settings and uninstalling it. You can change the variables there, under "Configure". Homeyard then restarts the app, and goes back to the old values if a container stops within a few seconds. Your choices stay when you update the app, and when you install it again with the data that you kept. The page also lists the variables that Homeyard manages, and why.

The store also has the images of [LinuxServer.io](https://www.linuxserver.io) that need no more than a `/config` folder and folders that you pick. Homeyard gets the list, and the variables of each image, from their API every day. `priv/linuxserver.yml` has what their data lacks, such as the variables for a password. When the catalog has an app with the same id, the store shows that one. If you installed the one of LinuxServer.io before that, you keep it, with its updates.

You choose once where your files live, when an app first needs it or under Settings, *Folders*. Homeyard makes `Photos`, `Movies`, `Shows`, `Music` and `Documents` there, and uses those that exist already. It fills them in when you install an app that has a folder with such a name, and you can pick others. Apps that manage their own files, such as Immich, keep them in Docker unless you pick a folder.

For other folders, you choose the places to pick them in, such as `/mnt/media`. There are none at first. Add them when you pick a folder, or in the settings. Apps keep their folders when you remove a place. If you shared folders one by one with Homeyard's container, those are places too. In production, you can also set places with `FOLDER_ROOTS`, separated by colons. You can't pick hidden folders, those of the system, or all of a home folder. Most apps run as the same user as Homeyard, so they can use the same files.

Some apps in the catalog, such as Immich, can keep their own files in a folder that you pick, instead of in a Docker volume. You can pick it when installing them, or move the files there later with "Move", under "Configure" on the app's page. Homeyard then stops the app and copies them to an empty folder. The old files stay until you delete them. When you uninstall such an app and keep its data, Homeyard remembers the folder for the next time. Homeyard never deletes folders that you connected, and doesn't back them up.

You update an installed app on its page, to the version in the catalog. The store lists all updates, and can install those from the catalog together. Homeyard makes a [backup](#backups) first, and doesn't update if that fails. If a container stops within a few seconds, Homeyard goes back to that backup. If the app breaks later, you can restore it yourself. "Skip the backup" updates without one.

The `homeyard.name` label of a container is the name that Homeyard shows. Add `homeyard.helper: "true"` to those that shouldn't be on the home screen, such as a database. When you uninstall an app, Homeyard removes its images, unless another container uses them.

Installed apps are in `apps_dev` in development. In production they are in `apps` next to the database, or in `APPS_PATH`. You can only open apps from the server itself, unless you change that in the settings or on the page of an app. Homeyard asks about it when you first open it from another device. Until then, it uses `APPS_BIND`. Apps get the timezone of the server, or the one under Settings, *Clock and timezone*.

### Graphics cards

Apps that can use a graphics card, such as Jellyfin and Plex to convert videos, have a setting for it on their page. It is off by default, and changing it restarts the app. For most apps, you also have to turn it on in the app itself.

  * Intel and AMD: the app gets `/dev/dri`, and the group of its devices. When Homeyard runs in a container, it has to see that folder, as it does with `/:/host` in `compose.yaml`
  * NVIDIA: install the driver and the [NVIDIA Container Toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html), and set that up for Docker

An app gets all cards of these kinds. Homeyard looks for them again when an app is updated or its backup is restored. In `priv/linuxserver.yml`, `gpu: true` is for images that can use one when the data of LinuxServer.io doesn't say so.

### Other apps

"Add from a Compose file" in the store installs an app that isn't in it. Paste the file, or use a link to it, such as its page on GitHub. Homeyard only downloads it at that moment, and doesn't follow later changes to it. Before installing, Homeyard shows what the file does, asks for its variables, and warns about settings that give the app control of the server. Homeyard can't build images, or use files that come with the Compose file, apart from an `.env` file.

Homeyard runs a copy of the file with the variables filled in. You can pick another folder for the ones in the file, or for a Docker volume, and other ports. Ports without an address get the one from the "App access" setting. Homeyard keeps the original as `compose.original.yml` in the app's folder.

"Edit the Compose file", under "Configure" on the app's page, changes all of this later. You also use it to update such an app. Homeyard makes a [backup](#backups) first, and goes back to it, with the old file and images, if a container stops within a few seconds. You can turn the backup off, such as when the disk is too full for one. Homeyard then can't undo changes to the app's data.

### Adopting apps

"Adopt apps" in the store lists what already runs with Docker Compose. Homeyard can then update these apps and edit their files. The files stay where they are, and nothing restarts. "Stop managing" leaves everything as it is. You can keep using `docker compose` yourself, as Homeyard reads the files again every time.

Updating or saving a file downloads the newest images and restarts what changed. Homeyard goes back to the old files and images when a container stops within a few seconds. Images that you build yourself aren't updated, and Homeyard can't make backups of adopted apps yet. When Homeyard runs in a container, it needs access to the folder of the app, and may write there to edit its files.

About once a day, Homeyard looks for newer images of these apps, and of apps from your own Compose file. The store says when there is one. Homeyard asks the registry of each image, such as Docker Hub, without downloading anything. It asks about one image at a time, with a pause in between. *Check for updates* on the app's page looks right away.

A tag such as `latest` or `18` can point to a newer image over time. *Update* downloads that image. For a tag of one version, such as `1.2.3`, Homeyard tells you which newer one there is, and you change the file yourself. For databases, Homeyard only looks within the same major version, as a newer one often can't read the old data. It skips images of a registry that needs an account.

### Backups

"Backups" on an app's page can back it up, and go back to a backup. A backup has the app's volumes, what it keeps in its own folder, its settings and its version. It doesn't have the folders that you connected. If an update fails, the database of an app goes back but the files in your folder don't. Homeyard stops the app while it copies the volumes, as a copy of a database that is in use may not work.

Before restoring, Homeyard makes a backup of how the app is now, and goes back to that if something fails. It keeps only the last of those. Homeyard also makes a backup before it updates an app of the store, or edits one of a Compose file. It keeps the last three of those.

A backup has the names of the images, and not the images themselves. With a tag such as `latest`, restoring goes back to the old data, but not always to the old version. Backups stay when you uninstall an app. Its page in the store then has them, and restoring one installs the app again.

Backups are in `backups` next to the database, or in `BACKUPS_PATH`, and in `data/backups` in development. Each is a folder that you can copy to another disk or machine, with the volumes as `.tar.gz` files. They also have the app's passwords, so keep them private. A backup on the same disk doesn't help when that disk breaks.

## Login

There is one password, which you choose on the first visit. A browser stays logged in when you close it, and when you restart or update Homeyard. You have to log in again after 90 days without opening Homeyard.

Under Settings, *Login* lets you change the password, which logs out all other browsers. You can also log out this browser, or all of them. Logging out also closes the open pages and terminals of a browser.

After 10 wrong passwords, a visitor has to wait for up to 15 minutes.

With [HTTPS](#https), you can also log in with a passkey, such as the fingerprint or face that unlocks your phone. Add one for each person or device under Settings, *Login*. All of them give the same access as the password. Removing one logs out the other browsers that used it. A passkey only works on the name that it was made on, so after changing the name of Homeyard, log in with the password and add new ones. Passkeys also work on `http://localhost:5000`, on the server itself.

If you forgot the password and have no passkey, or want to start over, make a file `reset-password` next to the database, and restart Homeyard. This also removes the passkeys. Whoever opens Homeyard next chooses the new password, so do this when nobody else can get there first:

```sh
sudo touch /var/lib/homeyard/reset-password
sudo docker restart homeyard         # or: sudo systemctl restart homeyard
```

Without HTTPS, browsers send the cookie of Homeyard to everything on the same name, also to apps on another port. So only install apps that you trust, or open Homeyard with HTTPS.

## HTTPS

Under Settings, *HTTPS* opens Homeyard on a name of your own domain, such as `https://homeyard.example.com`, with a certificate of [Let's Encrypt](https://letsencrypt.org) that every browser trusts. You need:

  * Two DNS records that lead to the address of the server in your own network: one for the name, and one for `*.` in front of it, which is for your apps later. The page shows what to add
  * A key for the company that manages the DNS of your domain. Homeyard uses it to prove that the domain is yours, so nothing has to be open to the internet. Cloudflare and ten others have a simple form, and [all others of lego](https://go-acme.github.io/lego/dns/) work with their variables

Homeyard runs two containers for this. [lego](https://go-acme.github.io/lego) gets the certificate, and only runs while it does that. [Caddy](https://caddyserver.com) serves Homeyard with the certificate, in the container `homeyard-caddy`. Homeyard starts it again when it is gone, and renews the certificate before it expires. The key is in the database of Homeyard. The certificates and the configuration of Caddy are in `certificates` next to the database. Don't change that configuration by hand, as Homeyard replaces it.

Caddy needs ports 80 and 443 of the server, and its firewall has to allow them. This doesn't work with Docker Desktop or rootless Docker.

**Only visitors with a private address, or from your Tailscale, can open Homeyard there**, and they still need the password. Don't forward these ports in your router, and don't put a tunnel or proxy in front of Caddy. Some of those hide where visitors come from, and then the whole internet could try to log in.

The address that Homeyard already has keeps working, also without Caddy. HTTPS also works when `BIND` is `127.0.0.1`, and everyone in your network can then open the login page. Apps open on the same name with their own port, and without HTTPS for now. Once you logged in with HTTPS, you can't log in without it on the same name, such as `http://homeyard.example.com:5000`. Use HTTPS, or the IP address.

If the name can't be found at home but exists elsewhere, your router probably hides names that lead to a home address. Look for *DNS rebind protection* in its settings.

## Alerts

Under Settings, *Alerts* sends a message when an app has a problem, and another when it works again:

  * It keeps crashing. Once isn't enough when Docker restarts it
  * It stopped with an error, and stays down
  * Its health check is failing

What you stop yourself isn't a problem, and neither is what Homeyard stops for an update or a backup. A problem is over when it has been gone for a minute, so one that comes and goes is one alert. Homeyard looks at all containers every 15 seconds, including those that it doesn't manage. It can't tell you that the server or Homeyard itself is down.

Homeyard sends messages to a topic of [ntfy](https://ntfy.sh), on their server or your own, or to a webhook. A webhook gets a `POST` with JSON, which has the `event` (`problem`, `works` or `test`), `app`, `problem` (`crashing`, `failed` or `unhealthy`), `title`, `message`, `time` and a `link` to the app. It also has `text` and `content`, with the title and message in one line. Homeyard tries again for a while when a message can't be sent. The settings list the last 50 problems, also without messages.

## Security

Found a security problem? [Report it privately](SECURITY.md), and not in a public issue.

## License

Homeyard has the [MIT license](LICENSE). The fonts Figtree and IBM Plex Mono have the SIL Open Font License, which is [next to them](priv/static/fonts).
