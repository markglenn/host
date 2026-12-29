ExUnit.start(exclude: if(Host.Metrics.Mac.mac?(), do: [], else: [:mac]))
Ecto.Adapters.SQL.Sandbox.mode(Host.Repo, :manual)
