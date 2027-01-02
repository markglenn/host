defmodule Homeyard.Gpu do
  @moduledoc """
  The graphics cards of this machine that apps can use.

  Those of Intel and AMD are devices in `/dev/dri`, which an app can get like any other.
  NVIDIA needs its Container Toolkit, which adds the driver to a container. Docker lists
  that as a runtime.
  """

  alias Homeyard.Docker.Client
  alias Homeyard.Machine

  @vendors %{"0x8086" => "Intel", "0x1002" => "AMD", "0x10de" => "NVIDIA"}

  @typedoc """
  One that isn't `ready?` is there, but Docker can't give it to an app yet. The groups
  are those that may use it.
  """
  @type t :: %{
          vendor: String.t(),
          kind: :dri | :nvidia,
          ready?: boolean(),
          groups: [non_neg_integer()]
        }

  @spec list() :: [t()]
  def list do
    found =
      for path <- Path.wildcard(Path.join(config(:sys, "/sys/class/drm"), "renderD*")),
          {:ok, id} <- [File.read(Path.join(path, "device/vendor"))],
          vendor = @vendors[String.trim(id)],
          do: {vendor, Path.basename(path)}

    {nvidia, others} = Enum.split_with(found, fn {vendor, _device} -> vendor == "NVIDIA" end)

    dri =
      for {vendor, devices} <- Enum.group_by(others, &elem(&1, 0), &elem(&1, 1)) do
        groups = Enum.map(devices, &group/1)

        %{
          vendor: vendor,
          kind: :dri,
          ready?: Enum.any?(groups),
          # Apps never need the group of root
          groups: groups |> Enum.filter(&(&1 && &1 > 0)) |> Enum.uniq()
        }
      end

    toolkit? = match?({:ok, %{"nvidia" => _}}, Client.list_runtimes())

    if toolkit? or nvidia != [],
      do: dri ++ [%{vendor: "NVIDIA", kind: :nvidia, ready?: toolkit?, groups: []}],
      else: dri
  end

  # Nil when it isn't there. In a container, Homeyard sees it through the folders it was given
  defp group(device) do
    with {:ok, path} <- Machine.local(Path.join(config(:dev, "/dev/dri"), device)),
         {:ok, %{gid: gid}} <- File.stat(path) do
      gid
    else
      _ -> nil
    end
  end

  defp config(key, default),
    do: :homeyard |> Application.get_env(__MODULE__, []) |> Keyword.get(key, default)
end
