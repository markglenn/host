defmodule Mix.Tasks.Homeyard.Catalog do
  @shortdoc "Replaces priv/catalog by the current one"

  @moduledoc """
  Replaces the copy of the catalog in `priv/catalog`, which a release comes with, by
  the one on GitHub. Run it before a release.

      mix homeyard.catalog
  """
  use Mix.Task

  alias Homeyard.Apps.Catalog

  @path "priv/catalog"

  @impl true
  def run(_args) do
    Mix.Task.run("app.config")
    {:ok, _apps} = Application.ensure_all_started([:finch, :yaml_elixir])
    {:ok, _pid} = Finch.start_link(name: Homeyard.Finch)

    case Catalog.download(Application.fetch_env!(:homeyard, Homeyard.Apps)[:catalog_url]) do
      {:ok, files, _etag} when files != %{} ->
        File.rm_rf!(@path)
        Catalog.write!(files, @path)
        Mix.shell().info("#{@path} has #{length(Catalog.read(@path))} apps")

      result ->
        Mix.raise("Can't download the catalog: #{inspect(result)}")
    end
  end
end
