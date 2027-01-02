defmodule HomeyardWeb.ConnCase do
  @moduledoc """
  This module defines the test case to be used by
  tests that require setting up a connection.

  Such tests rely on `Phoenix.ConnTest` and also
  import other functionality to make it easier
  to build common data structures and query the data layer.

  Finally, if the test case interacts with the database,
  we enable the SQL sandbox, so changes done to the database
  are reverted at the end of every test. If you are using
  PostgreSQL, you can even run database tests asynchronously
  by setting `use HomeyardWeb.ConnCase, async: true`, although
  this option is not recommended for other databases.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      # The default endpoint for testing
      @endpoint HomeyardWeb.Endpoint

      use HomeyardWeb, :verified_routes

      # Import conveniences for testing with connections
      import Plug.Conn
      import Phoenix.ConnTest
      import HomeyardWeb.ConnCase
    end
  end

  setup tags do
    Homeyard.DataCase.setup_sandbox(tags)
    conn = Phoenix.ConnTest.build_conn()

    # Tests of the login itself have the tag `logged_out`. Async ones don't open pages
    if tags[:async] || tags[:logged_out], do: {:ok, conn: conn}, else: {:ok, conn: log_in(conn)}
  end

  @doc """
  Waits until Homeyard is done with an app, as `assert_receive/2` does.

  The test can get that message before the pages do, as they get it one by one. So this
  also waits for the process that sends it, after which every page has it too.
  """
  defmacro assert_finished(message) do
    quote do
      ExUnit.Assertions.assert_receive(unquote(message), 5_000)
      HomeyardWeb.ConnCase.await_operations()
    end
  end

  @doc false
  def await_operations do
    for {_id, pid, _type, _modules} <- DynamicSupervisor.which_children(Homeyard.Apps.Supervisor),
        is_pid(pid) do
      ref = Process.monitor(pid)
      ExUnit.Assertions.assert_receive({:DOWN, ^ref, _, _, _}, 5_000)
    end

    :ok
  end

  @password "correct horse"

  @doc """
  Logs a browser in, with the password `"correct horse"`.
  """
  def log_in(conn) do
    # Writes first, as SQLite doesn't wait for others once a test has read something
    token =
      with {:error, _message} <- Homeyard.Login.set_up(@password, @password),
           {:ok, token} <- Homeyard.Login.log_in(@password, :test) do
        token
      else
        {:ok, token} -> token
      end

    conn
    |> Phoenix.ConnTest.init_test_session(%{})
    |> HomeyardWeb.Auth.log_in(token)
  end
end
