<h1>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/logo/dark.svg">
    <img src="docs/logo/light.svg" alt="Host" height="80">
  </picture>
</h1>

A web dashboard for the Docker containers on a home server. Open your apps, install new ones from a store, and see what needs attention.

![The home screen, with the apps, and widgets for storage, the weather, CPU, memory and Pi-hole](docs/screenshots/home.webp)

Install apps from the store:

![The store, with a list of apps to install](docs/screenshots/store.webp)

Start, stop and restart containers, and read their logs. An app with several containers, such as one with a database, is started and stopped as a whole, in the right order:

![The list of apps, with their status and what they use](docs/screenshots/manage.webp)

![The page of an app, with its logs](docs/screenshots/app.webp)

Open terminals in your containers, in one window with tabs and split view:

![Two containers next to each other in one tab](docs/screenshots/terminal.webp)

They keep running when you reload or close the window, or lose the connection, and are there on your other devices too. One that isn't open anywhere ends after a day, or after a minute when nothing was typed in it. Restarting Host ends them all.

| Keys in this window | |
|---|---|
| Alt + Shift + K | Go to any container |
| Alt + Shift + D | Split, with another shell in the same container |
| Alt + Shift + ← or → | Previous or next tab |
| Alt + Shift + ↑ or ↓ | Previous or next terminal in a tab |

Pick a theme:

![The settings, with the themes to choose from](docs/screenshots/themes.webp)

## Install with Docker

There is no release yet, so for now this builds Host from a copy of this repository:

```sh
git clone https://github.com/markglenn/host
cd host
sudo docker compose up --detach --build
```

[`compose.yaml`](compose.yaml) has the settings. Host is then at [`localhost:5000`](http://localhost:5000).

The first visit chooses [the password](#login). Who has it controls the server, so choose it before you let other machines in. Until you change that, Host can only be opened from the server itself. To use it from another machine, make a tunnel with `ssh -L 5000:localhost:5000 your-server`, or change `BIND` and `PHX_HOST`. Without [HTTPS](#https), others on the network could read the password when you log in.

Host uses the Docker of the server, so your apps run next to it, and keep running without it. The Docker socket gives it full control of the server. It also gets all folders, to let you pick those that an app can use. To give it less, replace `/:/host` in `compose.yaml` by the folders that you want to share, at any path:

```yaml
- /mnt/tank/media:/media
```

`/:/host:rslave` also shows disks that are connected later. If Docker says that `/` is not a shared mount, leave out `:rslave`, and restart Host after connecting a disk.

## Install without a container

This needs Linux with systemd, and [Docker](https://docs.docker.com/engine/install) with its Compose plugin. Once there is a release, this installs it. Until then, [build one yourself](#development) and give its file to `install.sh`. Run it with `sudo` as the user that Host should run as, as apps get access to folders of that user:

```sh
curl -fsSLO https://raw.githubusercontent.com/markglenn/host/main/install.sh
sudo sh install.sh
```

Host is then at [`localhost:5000`](http://localhost:5000), and starts with the machine. Run the script again to update it. When the new version doesn't start, the previous one is put back.

Here too, Host can only be opened from the machine itself. To change that, edit these settings in `/etc/host/host.env`, and run `sudo systemctl restart host`:

  * `BIND`: the address to listen on, `0.0.0.0` for all
  * `PHX_HOST`: the names and addresses that you open Host with in the browser, separated by commas
  * `APPS_BIND`: the same as `BIND`, for the apps that you install. The settings of Host can change it later

Host keeps its data in `/var/lib/host`, and its log is in `journalctl -u host`. To remove it, run `sudo sh install.sh --uninstall`. That keeps the data, the settings, and the apps that you installed.

## Development

The easiest way is the [dev container](https://containers.dev), which has everything that is needed. Open this folder in an editor that supports it, such as VS Code, and pick "Reopen in Container". It has a Docker of its own, so it starts without any containers, and leaves those of your machine alone.

Without it, you need Docker, Node.js, and the versions of Elixir and Erlang that are in the [`Dockerfile`](Dockerfile).

To start your Phoenix server:

  * Run `mix setup` to install and setup dependencies. The dev container has already done this
  * Start Phoenix endpoint with `mix phx.server` or inside IEx with `iex -S mix phx.server`

Now you can visit [`localhost:5000`](http://localhost:5000) from your browser.

To release a version, run `mix host.catalog` to include the current apps, change the version in `mix.exs`, and push a tag with the same version, such as `v0.1.0`. GitHub then tests, builds and publishes it. To install a build of your own, run `MIX_ENV=prod mix do assets.deploy + release` and give the `.tar.gz` file in `_build/prod` to `install.sh`.

## Database

Host has a SQLite database for your settings, such as the theme. Containers are read from Docker, and installed apps are [folders](#app-store). Development uses `data/host_dev.db`. In production, set `DATABASE_PATH` to a file outside the release directory, such as `/var/lib/host/host.db`.

## Themes

Each folder in `priv/themes` is a theme: a `theme.yml` and its wallpaper. To make one, copy a folder, and change its name and the `id`. A theme can't have CSS, only these values:

  * `mode`: `dark` or `light`, for scroll bars and other parts that the browser draws
  * `corners`: `round`, `soft` or `square`
  * `wallpaper`: a jpg, png or webp. It is blurred on every page but the home screen
  * `colors`: all of those in `priv/themes/dusk/theme.yml`, as `"#0a1420"`. The quotes are needed

The tests check that the text of every theme is readable. In pages, use the colors of the theme, such as `text-ink` and `bg-surface`, and not fixed ones like `text-white`. They are in `assets/tailwind.config.js`.

## Widgets

The parts of the home screen are widgets, which can be moved, removed and added with its Edit button. That also changes the order of apps, and hides them. Hidden apps are still under Manage, and in "Needs attention" when something is wrong. Those that are part of Host are modules in `lib/host_web/widgets`. A new one also goes in the list of `HostWeb.Widget`, and in the default layout of `Host.Home`.

The others show data from an app or a service, and are added with "New widget". Each folder in `priv/widgets` is one: a `widget.yml`. To make one, copy a folder, and change its name and the `id`. It has:

  * `size`: `small` or `wide`
  * `apps`: the ids of the apps that it is for, such as `[immich]`. Their pages in the store offer it. Leave it out for a service that isn't an app
  * `settings`: what to ask for. The `type` is `text`, `number`, `url`, `secret` or `choice`, which also has `options`
  * `fetch`: the `url` that answers with JSON, optionally with `headers` or `basic_auth`, and how often to ask with `every`, such as `5m`. Settings are used as `{id}`
  * `show`: what to take out of the answer. The `value` is where it is, such as `current.temperature`, or `items.0.name` in a list. Instead of only a path, a value can have `path`, `format` (`bytes`), `decimals`, `before`, `after`, and `names` for texts in place of values. The `type` is one of these, which can all have a `label`, and a `detail` that is another value:
    * `number`: only the value, which can also be a text
    * `progress`: a bar, with the `max` as a value or a number
    * `graph`: a line below the value. The `history` is where its numbers are. Without it, Host remembers the values while a page is open. With `from: lowest`, the graph doesn't start at zero
    * `list`: up to `limit` rows, 5 by default, from the list at `items`. The `value` and `detail` of a row start at its item. `@item` is the item itself, and `@key` and `@value` are for items such as `{"example.com": 12}`. The text in `empty` is for a list without items

For a service that needs more than one request, such as a login first, add a `script.lua` next to it, with `script: script.lua` under `fetch`. The `url` is then only the server, and `headers` and `basic_auth` are left to the script. It returns the data that `show` uses. See `priv/widgets/pi-hole` for an example. A script has the usual functions of [Lua](https://www.lua.org/manual/5.3/), without files and commands, and:

  * `settings`, such as `settings.password`. Those with `optional: true` can be empty texts
  * `http.get(path, options)`, `http.post` and `http.delete`. The path starts with `/`. The options can have `headers`, and `json` to send. The result has `status`, `headers`, `body` and `json`
  * `http.encode(text)`, to use a text in a path
  * `error("...")` to stop, with a text that is shown to the user, and `print`, which writes to the debug log

A script can make 10 requests, and is stopped after 10 seconds or when it uses too much memory.

The `url` starts with a server, or with a setting of type `url`. Host only contacts that server, shows it before the widget is added, and doesn't follow redirects. The settings are kept in the database, with the passwords as they are, so keep that file private.

The weather comes from [Open-Meteo](https://open-meteo.com), which is free for non-commercial use.

## App store

The apps in the store are in [a repository of their own](https://github.com/markglenn/host-catalog), which says how to add one. Host downloads it once a day when it has changed, or when you choose *Check for updates* at the bottom of the store, so apps can be added and updated without a new version of Host. The last download is kept for when there is no connection. To work on an app, start Host with `CATALOG_PATH` set to your copy of that repository.

With Claude Code, `/add-app paperless-ngx` makes the definition of an app, or updates it, in a copy of that repository in `../host-catalog`. It looks up the official Compose file, tries the app with Docker, and takes screenshots. Look at the result before you merge it.

`priv/catalog` is the copy that a release comes with. It is used until the first download, and again after an update of Host until the next one. Don't change it by hand: `mix host.catalog` replaces it by the current one.

When an app is installed, its page asks for the variables in its Compose file. They can be changed there later too, which restarts the app, and goes back when a container stops within a few seconds. What is chosen stays when the app is updated, and when it is installed again with the data that was kept. The page also lists the variables that Host manages, and why.

The store also has the images of [LinuxServer.io](https://www.linuxserver.io) that need no more than a `/config` folder and folders that you pick. The list comes from their API and is refreshed daily. `priv/linuxserver.yml` has what their data lacks, such as the variables for a password. The variables that an image can have are taken from their data. An app in the catalog replaces theirs with the same id in the store. Those who installed theirs keep it, with its updates.

Folders can be picked inside the home folder of the user that runs Host, `/mnt`, `/media`, `/run/media` and `/srv`. In a container, that is the home folder of every user, and the folders that were shared one by one. More places can be added in the settings. In production, `FOLDER_ROOTS` replaces the ones that are always there, separated by colons. Hidden folders can't be picked. Most apps run as the same user as Host, so they can use the same files.

Some apps in the catalog, such as Immich, can keep their own files in a folder that you pick, instead of in a Docker volume. You can pick it when installing them, or move the files there later with "Move", under "Configure" on the app's page in Manage. Host then stops the app and copies them to an empty folder. The old files stay until you delete them. When you uninstall such an app and keep its data, Host remembers the folder for the next time. Folders that you connected are never deleted, and aren't in backups.

Installed apps are updated from the store, to the version in the catalog. Host makes a [backup](#backups) first, and doesn't update when that fails. It goes back to that backup when a container stops within a few seconds. After that you can restore it yourself. "Skip the backup" updates without one.

Containers are named by their `host.name` label. Add `host.helper: "true"` to those that shouldn't be on the home screen, such as a database. The images of an app are removed when it is uninstalled, unless another container uses them.

Installed apps are in `apps_dev` in development. In production they are in `apps` next to the database, or in `APPS_PATH`. Apps can only be opened from the machine itself, unless that is changed in the settings. `APPS_BIND` is what is used until then. They get the timezone of the machine, or the one under Settings, *Clock and timezone*.

### Graphics cards

Apps that can use a graphics card, such as Jellyfin and Plex to convert videos, have a setting for it on their page. It is off until you turn it on, and the app is then restarted. Most also need it to be turned on in the app itself.

  * Intel and AMD: the app gets `/dev/dri`, and the group of its devices. When Host runs in a container, it has to see that folder, as it does with `/:/host` in `compose.yaml`
  * NVIDIA: install the driver and the [NVIDIA Container Toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html), and set that up for Docker

An app gets all cards of these kinds. Host looks for them again when an app is updated or its backup is restored. In `priv/linuxserver.yml`, `gpu: true` is for images that can use one when the data of LinuxServer.io doesn't say so.

### Other apps

"Add from a Compose file" in the store installs an app that isn't in it. Paste the file, or use a link to it, such as its page on GitHub. Host only downloads it at that moment, so later changes to it aren't followed. Host shows what the file does first, asks for its variables, and warns about settings that give it control of the machine. It can't build images, or use files that come with the Compose file, apart from an `.env` file.

Host runs a copy of the file with the variables filled in. You can pick another folder for the ones in the file, or for a Docker volume, and other ports. Ports without an address get the one from the "App access" setting. The original is kept as `compose.original.yml` in the app's folder.

"Edit" on the app's page changes all of this later, and is how to update such an app. Host makes a [backup](#backups) first, and goes back to it, with the old file and images, if a container stops within a few seconds. You can turn the backup off, such as when the disk is too full for one. Host then can't undo changes to the app's data.

### Adopting apps

"Adopt apps" in the store lists what already runs with Docker Compose. Host can then update it and edit its files. They stay where they are, nothing restarts, and "Stop managing" leaves everything as it is. You can keep using `docker compose` yourself, as Host reads the files again every time.

Updating or saving a file downloads the newest images and restarts what changed. Host goes back to the old files and images when a container stops within a few seconds. Images that you build yourself aren't updated, and Host can't make backups of adopted apps yet. When Host runs in a container, it needs access to the folder of the app, and may write there to edit its files.

Host looks about once a day for newer images of these apps and of those from your own Compose file, and the store says when there is one. For that it asks the registry of each image, such as Docker Hub, without downloading anything. It asks about one image at a time, with a pause in between. Under Manage, *Check for updates* looks right away. A tag such as `latest` or `18` can be for a newer image now, which *Update* downloads. For a tag of one version, such as `1.2.3`, Host tells you which newer one there is, and you change the file yourself. Databases are only compared within their major version, as a newer one often can't read the old data. Images of a registry that needs an account are left out.

### Backups

An app's page in the store can back it up, and go back to a backup. A backup has the app's volumes, what it keeps in its own folder, its settings and its version. It doesn't have the folders that you connected, so if an update fails, the database of an app goes back but the files in your folder don't. The app is stopped while its volumes are copied, as a copy of a database that is in use may not work.

Restoring first makes a backup of how the app is now, and goes back to that when something fails. Only the last of those is kept. Updating an app of the store, or editing one of a Compose file, also makes a backup first, and the last three of those are kept. A backup has the name of the images and not the images themselves, so with a tag such as `latest` it goes back to the old data, but not always to the old version. Backups stay when an app is uninstalled, and restoring one installs it again.

Backups are in `backups` next to the database, or in `BACKUPS_PATH`, and in `data/backups` in development. Each is a folder that you can copy to another disk or machine, with the volumes as `.tar.gz` files. They also have the app's passwords, so keep them private. A backup on the same disk doesn't help when that disk breaks.

## Login

There is one password, which the first visit chooses. A browser stays logged in when it is closed, and when Host restarts or is updated. It only has to log in again after 90 days without opening Host. Under Settings, *Login* changes the password, which logs out all other browsers, and logs out this browser or all of them. That also closes their open pages and terminals.

After 10 wrong passwords, a visitor has to wait for up to 15 minutes.

With [HTTPS](#https), you can also log in with a passkey, such as the fingerprint or face that unlocks your phone. Add one for each person or device under Settings, *Login*. All of them give the same access as the password. Removing one logs out the other browsers that used it. A passkey only works on the name that it was made on, so after changing the name of Host, log in with the password and add new ones. They also work on `http://localhost:5000`, on the server itself.

If you forgot the password and have no passkey, or want to start over, make a file `reset-password` next to the database, and restart Host. This also removes the passkeys. The next visit then chooses a new password, so do this when nobody else can get there first:

```sh
sudo touch /var/lib/host/reset-password
sudo docker restart host         # or: sudo systemctl restart host
```

Without HTTPS, browsers send the cookie of Host to everything on the same name, also to apps on another port. So only install apps that you trust, or open Host with HTTPS.

## HTTPS

Under Settings, *HTTPS* opens Host on a name of your own domain, such as `https://host.example.com`, with a certificate of [Let's Encrypt](https://letsencrypt.org) that every browser trusts. You need:

  * Two DNS records that lead to the address of the server in your own network: one for the name, and one for `*.` in front of it, which is for your apps later. The page shows what to add
  * A key for the company that manages the DNS of your domain. Host uses it to prove that the domain is yours, so nothing has to be open to the internet. Cloudflare and ten others have a simple form, and [all others of lego](https://go-acme.github.io/lego/dns/) work with their variables

Host does the rest, with two containers. [lego](https://go-acme.github.io/lego) gets the certificate, and only runs for a moment. [Caddy](https://caddyserver.com) uses it, in `host-caddy`, which Host starts again when it is gone. Host renews the certificate in time. The key is stored in the database of Host, and the certificates and the configuration of Caddy in `certificates` next to it. Don't change that configuration by hand, as Host replaces it.

Caddy needs ports 80 and 443 of the server, and its firewall has to allow them. This doesn't work with Docker Desktop or rootless Docker.

**Only visitors with a private address, or from your Tailscale, can open Host there**, and they still need the password. Don't forward these ports in your router, or put a tunnel or proxy in front of Caddy: some of those hide where visitors come from, and then the whole internet could try to log in.

This is next to the address that Host already has, which keeps working without Caddy. It also works when `BIND` is `127.0.0.1`: everyone in your network can then open its login page. Apps open on the same name with their own port, and without HTTPS for now. Once you logged in with HTTPS, you can't log in without it on the same name, such as `http://host.example.com:5000`. Use HTTPS, or the IP address.

If the name can't be found at home but exists elsewhere, your router probably hides names that lead to a home address. Look for *DNS rebind protection* in its settings.

## Alerts

Under Settings, *Alerts* sends a message when an app has a problem, and another when it works again:

  * It keeps crashing. Once isn't enough when Docker restarts it
  * It stopped with an error, and stays down
  * Its health check is failing

What you stop yourself isn't a problem, and neither is what Host stops for an update or a backup. A problem is only over when it is gone for a minute, so one that comes and goes is one alert. Host looks at all containers every 15 seconds, also those that it doesn't manage. It can't tell you that the server itself is down, or Host.

Messages go to a topic of [ntfy](https://ntfy.sh), on their server or your own, or to a webhook. A webhook gets a `POST` with JSON, which has the `event` (`problem`, `works` or `test`), `app`, `problem` (`crashing`, `failed` or `unhealthy`), `title`, `message`, `time` and a `link` to the app. It also has `text` and `content`, with the title and message in one line. Host tries again for a while when a message can't be sent. The settings list the last 50 problems, also without messages.

## Learn more

  * Official website: https://www.phoenixframework.org/
  * Guides: https://hexdocs.pm/phoenix/overview.html
  * Docs: https://hexdocs.pm/phoenix
  * Forum: https://elixirforum.com/c/phoenix-forum
  * Source: https://github.com/phoenixframework/phoenix

## License

Host has the [MIT license](LICENSE). The fonts Figtree and IBM Plex Mono have the SIL Open Font License, which is [next to them](priv/static/fonts).
