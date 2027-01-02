defmodule HomeyardWeb.CatalogController do
  use HomeyardWeb, :controller

  alias Homeyard.Apps.Catalog

  @doc """
  A screenshot of an app. Only files that its manifest names are served.
  """
  def screenshot(conn, %{"id" => id, "file" => file}) do
    with %{} = app <- Enum.find(Catalog.list(), &(&1.id == id)),
         true <- Enum.any?(app.screenshots, &(&1.file == file)),
         path = Path.join(app.path, file),
         true <- File.regular?(path) do
      conn
      |> put_resp_content_type(MIME.from_path(file), nil)
      |> put_resp_header("x-content-type-options", "nosniff")
      # The address changes with the contents
      |> put_resp_header("cache-control", "private, max-age=86400")
      |> send_file(200, path)
    else
      _ -> send_resp(conn, 404, "")
    end
  end
end
