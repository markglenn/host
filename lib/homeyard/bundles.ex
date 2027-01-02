defmodule Homeyard.Bundles do
  @moduledoc """
  Apps that go together, which are offered on the first visit.

  What they need is an estimate, to warn about a machine that is too small. They can be
  installed anyway.
  """

  alias Homeyard.Apps
  alias Homeyard.Apps.App
  alias Homeyard.Metrics

  @gigabyte 1_000_000_000

  # The first visitor of those in `accounts` becomes the administrator
  @bundles [
    %{
      id: "photos",
      name: "Keep my photos",
      text: "Back up the photos and videos on your phone, and find them by date, place or face.",
      apps: ["immich"],
      accounts: ["immich"],
      memory: 6,
      storage: 15
    },
    %{
      id: "media",
      name: "Manage my files, and watch my films and series",
      text:
        "Open your files in the browser, and play your films, series and music on any screen.",
      apps: ["filebrowser-quantum", "jellyfin"],
      accounts: ["jellyfin"],
      memory: 2,
      storage: 5
    }
  ]

  @type t :: %{
          id: String.t(),
          name: String.t(),
          text: String.t(),
          apps: [App.t()],
          # Why this machine may be too small
          problems: [String.t()]
        }

  @doc """
  The bundles that can be installed now, with the apps that aren't there yet.
  """
  @spec list(Metrics.t()) :: [t()]
  def list(metrics) do
    catalog = Map.new(Apps.list_catalog(), &{&1.id, &1})
    installed = MapSet.new(Apps.list_installed(), & &1.id)

    for bundle <- bundles(),
        Enum.all?(bundle.apps, &(catalog[&1] != nil and App.supported?(catalog[&1]))),
        apps = for(id <- bundle.apps, id not in installed, do: catalog[id]),
        apps != [] do
      bundle
      |> Map.take([:id, :name, :text])
      |> Map.merge(%{apps: apps, problems: problems(bundle, metrics)})
    end
  end

  @doc """
  The ids of all apps in the bundles, in their order.
  """
  @spec app_ids() :: [App.id()]
  def app_ids, do: bundles() |> Enum.flat_map(& &1.apps) |> Enum.uniq()

  @doc """
  Whether the first visitor of an app becomes its administrator.
  """
  @spec account?(App.id()) :: boolean()
  def account?(id), do: Enum.any?(bundles(), &(id in &1.accounts))

  defp problems(bundle, %{memory: memory, storage: storage}) do
    # A part of the memory is never counted, so one of 6 GB has a bit less
    memory_problem =
      if memory && memory.total < bundle.memory * @gigabyte * 0.9,
        do:
          "It needs about #{bundle.memory} GB of memory, and this server has #{size(memory.total)}."

    storage_problem =
      if storage && storage.free < bundle.storage * @gigabyte,
        do:
          "It needs about #{bundle.storage} GB of space without your files, and the disk has " <>
            "#{size(storage.free)} left."

    Enum.filter([memory_problem, storage_problem], & &1)
  end

  defp size(bytes), do: "#{:erlang.float_to_binary(bytes / @gigabyte, decimals: 1)} GB"

  # Tests have other apps
  defp bundles, do: Application.get_env(:homeyard, __MODULE__, @bundles)
end
