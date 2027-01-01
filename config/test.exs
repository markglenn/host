import Config

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :host, Host.Repo,
  database: Path.expand("../data/host_test#{System.get_env("MIX_TEST_PARTITION")}.db", __DIR__),
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: 5

# Tests must not reach the containers of this machine. Those that need Docker
# replace this with a fake one.
config :host, :docker_socket, "/nonexistent/docker.sock"

# Tests see the same CPU and memory on every machine
config :host, :proc, Path.expand("../test/support/proc", __DIR__)

# Without a graphics card. Tests that need one make it
config :host, Host.Gpu, sys: "/nonexistent/drm", dev: "/nonexistent/dri"

# Hashing a password is slow on purpose
config :host, Host.Login, iterations: 1

# Tests start it themselves
config :host, Host.Alerts, watch: false

config :host, Host.Https,
  serve: false,
  docker: Path.expand("../test/support/fake_https.sh", __DIR__),
  dir: Path.expand("../tmp/test_certificates#{System.get_env("MIX_TEST_PARTITION")}", __DIR__)

# The app store runs a script in place of Docker
config :host, Host.Apps,
  docker: Path.expand("../test/support/fake_compose.sh", __DIR__),
  compose: [Path.expand("../test/support/fake_compose.sh", __DIR__)],
  catalog_url: nil,
  image_updates: false,
  linuxserver_url: nil,
  start_check: 0,
  linuxserver_cache: Path.expand("../test/support/linuxserver.json", __DIR__),
  catalog_dir: Path.expand("../test/support/catalog", __DIR__),
  data_dir: Path.expand("../tmp/test_apps#{System.get_env("MIX_TEST_PARTITION")}", __DIR__),
  backups_dir: Path.expand("../tmp/test_backups#{System.get_env("MIX_TEST_PARTITION")}", __DIR__)

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :host, Host.Folders,
  roots: [Path.expand("../tmp/test_folders#{System.get_env("MIX_TEST_PARTITION")}", __DIR__)]

config :host, HostWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "qWCfADADd3ovNCQY+i9MFO3+52gbYX7Ow2GPeP+syjb5M5KpFcNVFHws56b/JNop",
  server: false

# In test we don't send emails.
config :host, Host.Mailer, adapter: Swoosh.Adapters.Test

# Disable swoosh api client as it is only required for production adapters.
config :swoosh, :api_client, false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

config :phoenix_live_view,
  # Enable helpful, but potentially expensive runtime checks
  enable_expensive_runtime_checks: true
