defmodule Host.Apps.App do
  @moduledoc """
  An app from the catalog, as described by its `app.yml`.

  The app is a folder named after its id, with a `docker-compose.yml` next to
  the manifest.
  """

  @enforce_keys [:id, :name, :version, :tagline, :port, :path]
  defstruct [:id, :name, :version, :tagline, :port, :path, :description, :website, :login]

  @type id :: String.t()

  @type t :: %__MODULE__{
          id: id(),
          name: String.t(),
          version: String.t(),
          tagline: String.t(),
          port: :inet.port_number(),
          path: Path.t(),
          description: String.t() | nil,
          website: String.t() | nil,
          login: %{username: String.t(), password: String.t()} | nil
        }

  @manifest "app.yml"

  def manifest, do: @manifest

  @doc """
  Reads the app in a folder.
  """
  @spec read(Path.t()) :: {:ok, t()} | {:error, String.t()}
  def read(path) do
    case YamlElixir.read_from_file(Path.join(path, @manifest)) do
      {:ok, manifest} when is_map(manifest) -> new(manifest, path)
      {:ok, _other} -> {:error, "is not a map"}
      {:error, error} -> {:error, Exception.message(error)}
    end
  end

  defp new(manifest, path) do
    with :ok <- validate_id(manifest["id"], path),
         :ok <- validate_texts(manifest, ~w(name version tagline)),
         :ok <- validate_port(manifest["port"]),
         {:ok, login} <- login(manifest["login"]) do
      {:ok,
       %__MODULE__{
         id: manifest["id"],
         name: manifest["name"],
         version: manifest["version"],
         tagline: manifest["tagline"],
         port: manifest["port"],
         path: path,
         description: manifest["description"],
         website: manifest["website"],
         login: login
       }}
    end
  end

  # The id becomes a folder and a Compose project, so it can't be just any text
  defp validate_id(id, path) do
    if is_binary(id) and id =~ ~r/\A[a-z0-9][a-z0-9-]*\z/ and id == Path.basename(path),
      do: :ok,
      else: {:error, "id must be lowercase letters, digits and dashes, and match the folder"}
  end

  defp validate_texts(manifest, keys) do
    case Enum.reject(keys, &(is_binary(manifest[&1]) and manifest[&1] != "")) do
      [] -> :ok
      missing -> {:error, "must have text for #{Enum.join(missing, ", ")}"}
    end
  end

  defp validate_port(port) when port in 1024..65_535, do: :ok
  defp validate_port(_port), do: {:error, "port must be from 1024 to 65535"}

  defp login(nil), do: {:ok, nil}

  defp login(%{"username" => username, "password" => password})
       when is_binary(username) and is_binary(password),
       do: {:ok, %{username: username, password: password}}

  defp login(_login), do: {:error, "login must have a username and password"}
end
