defmodule Homeyard.Repo do
  use Ecto.Repo,
    otp_app: :homeyard,
    adapter: Ecto.Adapters.SQLite3
end
