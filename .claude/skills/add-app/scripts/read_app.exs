# Shows an app of the catalog as Homeyard reads it:
#
#     MIX_ENV=test mix run --no-start read_app.exs <id>

alias Homeyard.Apps.{App, Environment}

[id] = System.argv()
catalog = System.get_env("HOMEYARD_CATALOG") || Path.expand("../../../../../homeyard-catalog", __DIR__)
{:ok, _apps} = Application.ensure_all_started(:yaml_elixir)

case App.read(Path.join([catalog, "apps", id])) do
  {:ok, app} ->
    IO.puts("#{app.name} #{app.version}: #{app.tagline}")
    unless App.supported?(app), do: IO.puts("Needs Homeyard #{app.requires_homeyard}")

    for folder <- app.folders do
      kind = if folder.data, do: "its own files", else: "extra"
      IO.puts("  #{folder.path}: folder with #{kind}. #{folder.description || "NO DESCRIPTION"}")
    end

    for entry <- Environment.list(app) do
      about =
        cond do
          entry.managed -> "managed: #{entry.managed}"
          entry.variable == "APP_PASSWORD" -> "generated password. #{entry.description}"
          entry.group == :common -> "from this machine"
          entry.group == :optional -> "not set. #{entry.description}"
          true -> "#{inspect(entry.default)}. #{entry.description || "NO DESCRIPTION"}"
        end

      IO.puts("  #{entry.name}: #{about}")
    end

  {:error, message} ->
    IO.puts("Homeyard can't read it: #{message}")
    System.halt(1)
end
