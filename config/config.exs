# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :homeyard,
  ecto_repos: [Homeyard.Repo],
  generators: [timestamp_type: :utc_datetime]

# Configures the endpoint
config :homeyard, HomeyardWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: HomeyardWeb.ErrorHTML, json: HomeyardWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Homeyard.PubSub,
  live_view: [signing_salt: "HrfgI6qs"]

# Configures the mailer
#
# By default it uses the "Local" adapter which stores the emails
# locally. You can see the emails in your browser, at "/dev/mailbox".
#
# For production it's recommended to configure a different adapter
# at the `config/runtime.exs`.
config :homeyard, Homeyard.Mailer, adapter: Swoosh.Adapters.Local

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.17.11",
  homeyard: [
    args:
      ~w(js/app.ts --bundle --target=es2017 --outdir=../priv/static/assets --external:/fonts/* --external:/images/*),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => Path.expand("../deps", __DIR__)}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "3.4.0",
  homeyard: [
    args: ~w(
      --config=tailwind.config.js
      --input=css/app.css
      --output=../priv/static/assets/app.css
    ),
    cd: Path.expand("../assets", __DIR__)
  ]

# Configures Elixir's Logger
config :logger, :console,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# These stay out of the logs, also when they are part of a longer name
config :phoenix, :filter_parameters, [
  "password",
  "passkey",
  "secret",
  "token",
  "variables",
  "text"
]

config :tesla, :adapter, {Tesla.Adapter.Finch, name: Homeyard.Finch}

# The app store. Every environment sets the folder that apps are installed in.
#
# Apps are only reachable from this machine, unless `bind` is another address.
config :homeyard, Homeyard.Apps,
  docker: "docker",
  compose: ["docker", "compose"],
  bind: "127.0.0.1",
  # How long a changed app has to keep running, in milliseconds
  start_check: 5_000,
  # Whether to look for newer images by itself
  image_updates: true,
  catalog_url: "https://codeload.github.com/homeyardapp/homeyard-catalog/tar.gz/refs/heads/main",
  linuxserver_url: "https://api.linuxserver.io/api/v1/images?include_config=true"

# Where to look for a newer release of Homeyard itself
config :homeyard, Homeyard.Updates,
  url: "https://api.github.com/repos/homeyardapp/homeyard/releases/latest"

# Only used on macOS, to measure the CPU and memory. It would also log warnings
# about disks that are full, such as those of simulators, and about memory.
if :os.type() == {:unix, :darwin} do
  config :os_mon,
    start_disksup: false,
    system_memory_high_watermark: 1.0,
    process_memory_high_watermark: 1.0
end

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
