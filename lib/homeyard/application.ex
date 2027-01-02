defmodule Homeyard.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children =
      [
        HomeyardWeb.Telemetry,
        Homeyard.Repo,
        # A release has no Mix to run the migrations with
        {Ecto.Migrator, repos: [Homeyard.Repo], skip: is_nil(System.get_env("RELEASE_NAME"))},
        Homeyard.Login,
        Homeyard.Login.Attempts,
        Homeyard.Login.Challenges,
        {DNSCluster, query: Application.get_env(:homeyard, :dns_cluster_query) || :ignore},
        {Phoenix.PubSub, name: Homeyard.PubSub},
        # Start the Finch HTTP client for sending emails
        {Finch, name: Homeyard.Finch},
        # Start a worker by calling: Homeyard.Worker.start_link(arg)
        # {Homeyard.Worker, arg},
        {Registry, keys: :unique, name: Homeyard.Apps.Registry},
        {DynamicSupervisor, name: Homeyard.Apps.Supervisor},
        {Task.Supervisor, name: Homeyard.Apps.TaskSupervisor},
        Homeyard.Updates,
        Homeyard.Apps.Catalog,
        Homeyard.Apps.LinuxServer,
        {Task, &Homeyard.Apps.resume_interrupted/0},
        Homeyard.Apps.ImageUpdates,
        {Task.Supervisor, name: Homeyard.Widgets.TaskSupervisor},
        Homeyard.Widgets.Poller,
        Homeyard.Terminals,
        {Task.Supervisor, name: Homeyard.Alerts.TaskSupervisor},
        Homeyard.Alerts.Watcher,
        {Homeyard.Docker.EventWatcher, "/var/run/docker.sock"},
        # Start to serve requests
        HomeyardWeb.Endpoint,
        {Task.Supervisor, name: Homeyard.Https.TaskSupervisor}
      ] ++ https()

    children =
      if Homeyard.Metrics.Mac.mac?(), do: [Homeyard.Metrics.Mac | children], else: children

    # See https://hexdocs.pm/elixir/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Homeyard.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    HomeyardWeb.Endpoint.config_change(changed, removed)
    :ok
  end

  # Tests start it themselves, as it uses the database
  defp https do
    if Application.get_env(:homeyard, Homeyard.Https, [])[:serve] == false,
      do: [],
      else: [Homeyard.Https.Server]
  end
end
