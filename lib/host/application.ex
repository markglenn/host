defmodule Host.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children =
      [
        HostWeb.Telemetry,
        Host.Repo,
        # A release has no Mix to run the migrations with
        {Ecto.Migrator, repos: [Host.Repo], skip: is_nil(System.get_env("RELEASE_NAME"))},
        Host.Login,
        Host.Login.Attempts,
        Host.Login.Challenges,
        {DNSCluster, query: Application.get_env(:host, :dns_cluster_query) || :ignore},
        {Phoenix.PubSub, name: Host.PubSub},
        # Start the Finch HTTP client for sending emails
        {Finch, name: Host.Finch},
        # Start a worker by calling: Host.Worker.start_link(arg)
        # {Host.Worker, arg},
        {Registry, keys: :unique, name: Host.Apps.Registry},
        {DynamicSupervisor, name: Host.Apps.Supervisor},
        {Task.Supervisor, name: Host.Apps.TaskSupervisor},
        Host.Apps.Catalog,
        Host.Apps.LinuxServer,
        {Task, &Host.Apps.resume_interrupted/0},
        Host.Apps.ImageUpdates,
        {Task.Supervisor, name: Host.Widgets.TaskSupervisor},
        Host.Widgets.Poller,
        Host.Terminals,
        {Task.Supervisor, name: Host.Alerts.TaskSupervisor},
        Host.Alerts.Watcher,
        {Host.Docker.EventWatcher, "/var/run/docker.sock"},
        # Start to serve requests
        HostWeb.Endpoint,
        {Task.Supervisor, name: Host.Https.TaskSupervisor}
      ] ++ https()

    children = if Host.Metrics.Mac.mac?(), do: [Host.Metrics.Mac | children], else: children

    # See https://hexdocs.pm/elixir/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Host.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    HostWeb.Endpoint.config_change(changed, removed)
    :ok
  end

  # Tests start it themselves, as it uses the database
  defp https do
    if Application.get_env(:host, Host.Https, [])[:serve] == false,
      do: [],
      else: [Host.Https.Server]
  end
end
