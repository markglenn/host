defmodule Homeyard.Apps.GpuAccess do
  @moduledoc """
  Gives an app the graphics cards of this machine.

  As for `Homeyard.Apps.Mounts`, the Compose file is the only record of it, and only the
  service named `server` is changed. What was there before is kept in that file under
  `x-homeyard-gpu`, which Compose ignores, to go back to it.
  """

  alias Homeyard.Gpu

  @original "x-homeyard-gpu"
  @changed ~w(devices group_add deploy)

  @spec on?(String.t()) :: boolean()
  def on?(text) do
    case YamlElixir.read_from_string(text) do
      {:ok, %{@original => _}} -> true
      _ -> false
    end
  end

  @doc """
  Turns it on or off. Cards that Docker can't give to an app are left out, as the app
  wouldn't start. It stays on without any, for when there is one again.
  """
  @spec put(String.t(), boolean(), [Gpu.t()]) :: String.t()
  def put(text, on?, gpus) do
    current = YamlElixir.read_from_string!(text)
    compose = reset(current)
    compose = if on?, do: add(compose, Enum.filter(gpus, & &1.ready?)), else: compose
    if compose == current, do: text, else: Jason.encode!(compose, pretty: true)
  end

  defp add(compose, gpus) do
    server = compose["services"]["server"]
    dri = Enum.filter(gpus, &(&1.kind == :dri))
    groups = dri |> Enum.flat_map(& &1.groups) |> Enum.uniq() |> Enum.map(&to_string/1)

    server =
      server
      |> append(["devices"], if(dri != [], do: ["/dev/dri:/dev/dri"], else: []))
      |> append(["group_add"], groups)
      |> append(
        ["deploy", "resources", "reservations", "devices"],
        if(Enum.any?(gpus, &(&1.kind == :nvidia)), do: [nvidia()], else: [])
      )

    compose
    |> Map.put(@original, Map.take(compose["services"]["server"], @changed))
    |> put_in(["services", "server"], server)
  end

  # Video is for converting it, and compute for changing its colors
  defp nvidia do
    %{
      "driver" => "nvidia",
      "count" => "all",
      "capabilities" => ["gpu", "compute", "video", "utility"]
    }
  end

  defp append(map, _path, []), do: map
  defp append(map, [key], values), do: Map.update(map, key, values, &Enum.uniq(&1 ++ values))

  defp append(map, [key | path], values),
    do: Map.put(map, key, append(map[key] || %{}, path, values))

  defp reset(compose) do
    case Map.pop(compose, @original) do
      {nil, compose} ->
        compose

      {original, compose} ->
        update_in(
          compose,
          ["services", "server"],
          &(&1 |> Map.drop(@changed) |> Map.merge(original))
        )
    end
  end
end
