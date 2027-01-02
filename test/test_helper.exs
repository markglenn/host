ExUnit.start(exclude: if(Homeyard.Metrics.Mac.mac?(), do: [], else: [:mac]))
Ecto.Adapters.SQL.Sandbox.mode(Homeyard.Repo, :manual)
