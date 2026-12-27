# Host

A web dashboard for the Docker containers on a home server. Open your apps, install new ones from a store, and see what needs attention.

![The home screen, with the apps, storage, CPU and memory](docs/screenshots/home.webp)

Install apps from the store:

![The store, with a list of apps to install](docs/screenshots/store.webp)

Start, stop and restart containers, and read their logs:

![The list of apps, with the logs of the selected one](docs/screenshots/manage.webp)

Open a terminal in a container:

![A shell in a container](docs/screenshots/terminal.webp)

## Install on a server

There is no release yet, so for now you need to [build one yourself](#development) and give its file to `install.sh`. Once there is, this is how to install it.

This needs Linux with systemd, and [Docker](https://docs.docker.com/engine/install) with its Compose plugin. Run it with `sudo` as the user that Host should run as, as apps get access to folders of that user:

```sh
curl -fsSLO https://raw.githubusercontent.com/markglenn/host/main/install.sh
sudo sh install.sh
```

Host is then at [`localhost:5000`](http://localhost:5000), and starts with the machine. Run the script again to update it. When the new version doesn't start, the previous one is put back.

**Host has no login yet.** Anyone who can open it controls the machine, so it can only be opened from the machine itself. To use it from another one, make a tunnel with `ssh -L 5000:localhost:5000 your-server`. On a network that you trust, you can instead change these settings in `/etc/host/host.env`, and run `sudo systemctl restart host`:

  * `BIND`: the address to listen on, `0.0.0.0` for all
  * `PHX_HOST`: the names and addresses that you open Host with in the browser, separated by commas
  * `APPS_BIND`: the same as `BIND`, for the apps that you install

Host keeps its data in `/var/lib/host`, and its log is in `journalctl -u host`. To remove it, run `sudo sh install.sh --uninstall`. That keeps the data, the settings, and the apps that you installed.

## Development

To start your Phoenix server:

  * Run `mix setup` to install and setup dependencies
  * Start Phoenix endpoint with `mix phx.server` or inside IEx with `iex -S mix phx.server`

Now you can visit [`localhost:5000`](http://localhost:5000) from your browser.

To release a version, change it in `mix.exs`, and push a tag with the same version, such as `v0.1.0`. GitHub then tests, builds and publishes it. To install a build of your own, run `MIX_ENV=prod mix do assets.deploy + release` and give the `.tar.gz` file in `_build/prod` to `install.sh`.

## Database

Host has a SQLite database, but doesn't store anything in it yet. Containers are read from Docker, and installed apps are [folders](#app-store). Development uses `data/host_dev.db`. In production, set `DATABASE_PATH` to a file outside the release directory, such as `/var/lib/host/host.db`.

## App store

The apps in the store are the folders in `priv/catalog`. Each has an `app.yml` that describes the app, and a `docker-compose.yml` that runs it with these variables:

  * `APP_BIND` and `APP_PORT`: the address and port to publish the web page on
  * `APP_TIMEZONE`: the timezone of the machine
  * `APP_PASSWORD` and `APP_SECRET`: generated for each app, and the same when it is installed again

The store also has the images of [LinuxServer.io](https://www.linuxserver.io) that need no more than a `/config` folder and folders that you pick. The list comes from their API and is refreshed daily. `priv/linuxserver.yml` has what their data lacks, such as the variables for a password. An app in `priv/catalog` replaces theirs with the same id.

Folders can be picked inside the home folder of the user that runs Host, `/mnt`, `/media`, `/run/media` and `/srv`. In production, `FOLDER_ROOTS` replaces these places, separated by colons. Hidden folders can't be picked. Apps run as the same user as Host, so they can use the same files.

Installed apps are updated from the store, to the version in the catalog. An update can't be undone once the app has started, as it may have changed its data. So don't raise the major version of a database in `priv/catalog`: most can't read the data of an older one. Set `major_steps: true` for an app that can't skip a major version, and `changes_url` to link to its release notes.

Containers are named by their `host.name` label. Add `host.helper: "true"` to those that shouldn't be on the home screen, such as a database. Keep data in named volumes, so it can be kept when the app is uninstalled.

Installed apps are in `apps_dev` in development. In production they are in `apps` next to the database, or in `APPS_PATH`. Apps can only be opened from the machine itself, unless `APPS_BIND` is set to another address, such as `0.0.0.0`. Host has no login yet, so don't expose it to a network you don't trust.

## Learn more

  * Official website: https://www.phoenixframework.org/
  * Guides: https://hexdocs.pm/phoenix/overview.html
  * Docs: https://hexdocs.pm/phoenix
  * Forum: https://elixirforum.com/c/phoenix-forum
  * Source: https://github.com/phoenixframework/phoenix
