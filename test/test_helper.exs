# Those with the tag `online` need internet
ExUnit.start(exclude: [:online] ++ if(Homeyard.Metrics.Mac.mac?(), do: [], else: [:mac]))
Ecto.Adapters.SQL.Sandbox.mode(Homeyard.Repo, :manual)
