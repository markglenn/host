defmodule Homeyard.Containers.Container do
  defstruct [
    :id,
    :name,
    :compose_project,
    :image,
    :status,
    :exit_code,
    :ports,
    :raw
  ]

  alias Homeyard.Containers.PortBinding

  @type id :: String.t()

  @type t :: %__MODULE__{
          id: id(),
          name: String.t(),
          compose_project: String.t() | nil,
          image: String.t(),
          status: String.t(),
          exit_code: integer() | nil,
          raw: map(),
          ports: [PortBinding.t()]
        }

  @spec new(map()) :: t()
  def new(
        %{
          "Id" => id,
          "Name" => name,
          "State" => %{"Status" => status},
          "Config" => %{"Image" => image},
          "HostConfig" => %{"PortBindings" => ports}
        } = container
      ) do
    compose_project = get_compose_info(container)
    exit_code = get_in(container, ["State", "ExitCode"])

    %__MODULE__{
      id: id,
      name: get_name(container, name),
      compose_project: compose_project,
      image: image,
      status: status,
      exit_code: exit_code,
      ports: Enum.map(ports, &PortBinding.new/1),
      raw: container
    }
  end

  def new(
        %{
          "Id" => id,
          "Names" => [name | _],
          "State" => status,
          "Ports" => ports,
          "Image" => image
        } =
          container
      ) do
    compose_project = get_compose_info(container)

    %__MODULE__{
      id: id,
      name: get_name(container, name),
      compose_project: compose_project,
      image: image,
      status: status,
      ports: Enum.map(ports, &PortBinding.new/1),
      raw: container
    }
  end

  @doc """
  Groups the Docker statuses into what they mean for the user.

  Docker reports `restarting` while it waits to restart a container that
  exited. Restarting a container from Homeyard has the same status, but isn't a
  crash.
  """
  @spec state(t()) :: :running | :crashing | :busy | :stopped
  def state(%__MODULE__{status: "running"}), do: :running
  def state(%__MODULE__{status: "dead"}), do: :crashing

  def state(%__MODULE__{status: "restarting", raw: %{"State" => "restarting"}}), do: :crashing

  def state(%__MODULE__{status: status}) when status in ["restarting", "starting", "stopping"],
    do: :busy

  def state(%__MODULE__{}), do: :stopped

  # Published ports of these are never a web page
  @other_services ~w(21 22 25 53 445 1433 1883 3306 5432 5672 6379 11211 27017)

  @doc """
  The published port that most likely serves the container's web page.

  Docker knows no ports of a container that uses the network of the machine
  directly, so that only has the one in its label.
  """
  @spec web_port(t()) :: PortBinding.t() | nil
  def web_port(%__MODULE__{raw: %{"HostConfig" => %{"NetworkMode" => "host"}}} = container) do
    if port = web_port_label(container),
      do: %PortBinding{host_port: port, container_port: port, protocol: :tcp}
  end

  def web_port(%__MODULE__{ports: ports} = container) do
    # Apps from the store with more than one port have a label with the right one
    web_port = web_port_label(container)

    ports
    |> Enum.filter(&(is_nil(web_port) or to_string(&1.container_port) == web_port))
    |> Enum.filter(
      &(&1.host_port && &1.protocol == :tcp &&
          to_string(&1.container_port) not in @other_services)
    )
    # The same port can be on several addresses, and not all of them may be for others
    |> Enum.min_by(
      &{&1.host_port |> to_string() |> String.to_integer(),
       PortBinding.reach(&1) == :this_machine},
      fn -> nil end
    )
  end

  @doc """
  What is wrong with the container, or `nil` when nothing is.
  """
  @spec problem(t()) :: :crashing | :failed | :unhealthy | nil
  def problem(%__MODULE__{} = container) do
    case state(container) do
      :crashing ->
        :crashing

      # 137 and 143 are from being stopped
      :stopped ->
        if last_exit_code(container) not in [nil, 0, 137, 143], do: :failed

      :running ->
        if status_text(container) =~ "(unhealthy)", do: :unhealthy

      :busy ->
        nil
    end
  end

  @doc """
  The exit code from a listed container, which Docker only has as text.
  """
  @spec last_exit_code(t()) :: integer() | nil
  def last_exit_code(%__MODULE__{exit_code: nil} = container) do
    case Regex.run(~r/^(?:Exited|Restarting) \((\d+)\)/, status_text(container)) do
      [_, code] -> String.to_integer(code)
      nil -> nil
    end
  end

  def last_exit_code(%__MODULE__{exit_code: exit_code}), do: exit_code

  @doc """
  Docker's own description, such as `Up 3 hours`.
  """
  @spec status_text(t()) :: String.t()
  def status_text(%__MODULE__{raw: %{"Status" => status}}) when is_binary(status), do: status
  def status_text(%__MODULE__{}), do: ""

  @doc """
  Whether the container only supports another one, such as an app's database.
  """
  @spec helper?(t()) :: boolean()
  def helper?(%__MODULE__{raw: raw}), do: labels(raw)["homeyard.helper"] == "true"

  @doc """
  The container port that is labeled as the web page.
  """
  @spec web_port_label(t()) :: String.t() | nil
  def web_port_label(%__MODULE__{raw: raw}), do: labels(raw)["homeyard.web_port"]

  @doc """
  Whether the port that is labeled as the web page needs HTTPS.
  """
  @spec https_label?(t()) :: boolean()
  def https_label?(%__MODULE__{raw: raw}), do: labels(raw)["homeyard.scheme"] == "https"

  @doc """
  The address of the app's logo, for apps from the store.
  """
  @spec logo(t()) :: String.t() | nil
  def logo(%__MODULE__{raw: raw}) do
    case labels(raw)["homeyard.logo"] do
      "https://" <> _ = url -> url
      _ -> nil
    end
  end

  @doc """
  The project, service and number that Docker Compose gave the container.
  """
  @spec compose_service(t()) :: {String.t(), String.t(), String.t()} | nil
  def compose_service(%__MODULE__{raw: raw}) do
    case labels(raw) do
      %{"com.docker.compose.project" => project, "com.docker.compose.service" => service} = labels ->
        {project, service, labels["com.docker.compose.container-number"] || "1"}

      _ ->
        nil
    end
  end

  @doc """
  The name among the other containers of its Compose project.
  """
  @spec service_name(t()) :: String.t()
  def service_name(%__MODULE__{raw: raw} = container) do
    labels = labels(raw)
    # Those of `docker compose run` have the service of another container
    own_name? = labels["homeyard.name"] != nil or labels["com.docker.compose.oneoff"] == "True"

    case compose_service(container) do
      {_project, service, "1"} when not own_name? -> service
      {_project, service, number} when not own_name? -> "#{service} #{number}"
      _ -> container.name
    end
  end

  # Apps from the store have a label with a name that is nicer to read
  defp get_name(container, name),
    do: labels(container)["homeyard.name"] || String.replace_leading(name, "/", "")

  defp get_compose_info(container), do: labels(container)["com.docker.compose.project"]

  defp labels(container),
    do: get_in(container, ["Config", "Labels"]) || container["Labels"] || %{}
end
