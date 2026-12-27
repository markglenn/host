# Host

A web dashboard for the Docker containers on a home server. Open your apps, install new ones from a store, and see what needs attention.

![The home screen, with the apps, storage, CPU and memory](docs/screenshots/home.webp)

Install apps from the store:

![The store, with a list of apps to install](docs/screenshots/store.webp)

Start, stop and restart containers, and read their logs:

![The list of apps, with the logs of the selected one](docs/screenshots/manage.webp)

Open a terminal in a container:

![A shell in a container](docs/screenshots/terminal.webp)

## Getting started

To start your Phoenix server:

  * Run `mix setup` to install and setup dependencies
  * Start Phoenix endpoint with `mix phx.server` or inside IEx with `iex -S mix phx.server`

Now you can visit [`localhost:5000`](http://localhost:5000) from your browser.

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

Ready to run in production? Please [check our deployment guides](https://hexdocs.pm/phoenix/deployment.html).

## Learn more

  * Official website: https://www.phoenixframework.org/
  * Guides: https://hexdocs.pm/phoenix/overview.html
  * Docs: https://hexdocs.pm/phoenix
  * Forum: https://elixirforum.com/c/phoenix-forum
  * Source: https://github.com/phoenixframework/phoenix
