# Shows an app of the catalog as Host reads it:
#
#     MIX_ENV=test mix run --no-start read_app.exs <id>

alias Host.Apps.{App, Environment}

[id] = System.argv()
catalog = System.get_env("HOST_CATALOG") || Path.expand("../../../../../host-catalog", __DIR__)
{:ok, _apps} = Application.ensure_all_started(:yaml_elixir)

case App.read(Path.join([catalog, "apps", id])) do
  {:ok, app} ->
    IO.puts("#{app.name} #{app.version}: #{app.tagline}")
    unless App.supported?(app), do: IO.puts("Needs Host #{app.requires_host}")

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
    IO.puts("Host can't read it: #{message}")
    System.halt(1)
end
