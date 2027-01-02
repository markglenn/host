defmodule Homeyard.Apps.Project do
  @moduledoc """
  The containers of a Compose project, whoever started it.
  """

  alias Homeyard.Containers
  alias Homeyard.Containers.Container
  alias Homeyard.Docker.Client

  @label "com.docker.compose."

  @spec label(Container.t(), String.t()) :: String.t() | nil
  def label(container, name), do: (container.raw["Labels"] || %{})[@label <> name]

  @spec containers(String.t()) :: {:ok, [Container.t()]} | {:error, String.t()}
  def containers(project) do
    case Containers.fetch_containers() do
      {:ok, containers} -> {:ok, Enum.filter(containers, &(&1.compose_project == project))}
      {:error, reason} -> {:error, Client.error_message(reason)}
    end
  end

  @doc """
  Whether all containers are stopped. An app that was stopped by the user
  shouldn't start by changing it.
  """
  @spec stopped?(String.t()) :: boolean()
  def stopped?(project) do
    case containers(project) do
      {:ok, [_ | _] = containers} -> Enum.all?(containers, &(Container.state(&1) == :stopped))
      _ -> false
    end
  end

  @doc """
  The images that the containers have now, for `restore_images/1`.
  """
  @spec images(String.t()) :: [{id :: String.t(), name :: String.t()}]
  def images(project) do
    case containers(project) do
      {:ok, containers} ->
        # Those without a name have none to put back
        for %{image: name, raw: %{"ImageID" => id}} <- containers,
            not String.contains?(name, "@") and not String.starts_with?(name, "sha256:"),
            uniq: true,
            do: {id, name}

      {:error, _message} ->
        []
    end
  end

  @doc """
  Gives images their name back. A name like `app:latest` is for another image once
  a newer one is downloaded, so the old Compose file wouldn't be enough to go back.
  """
  @spec restore_images([{String.t(), String.t()}]) :: :ok
  def restore_images(images),
    do: Enum.each(images, fn {id, name} -> Client.tag_image(id, name) end)

  @doc """
  Checks that no container stops right after it was started, which Docker doesn't
  see as a failure. Calls `logs` with the service of one that does.
  """
  @spec check_started(String.t(), (String.t() -> String.t()), non_neg_integer()) ::
          :ok | {:error, String.t()}
  def check_started(project, logs, waited \\ 0) do
    with {:ok, containers} <- containers(project) do
      failed =
        Enum.find(containers, fn container ->
          container.raw["State"] in ["restarting", "dead"] or
            to_string(container.raw["Status"]) =~ ~r/\AExited \([^0]/
        end)

      cond do
        failed ->
          service = label(failed, "service")

          {:error,
           String.trim("#{service} stopped right after it was started\n#{logs.(service)}")}

        waited >= Application.fetch_env!(:homeyard, Homeyard.Apps)[:start_check] ->
          :ok

        true ->
          Process.sleep(500)
          check_started(project, logs, waited + 500)
      end
    end
  end
end
