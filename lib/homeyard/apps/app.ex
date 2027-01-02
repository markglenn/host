defmodule Homeyard.Apps.App do
  @moduledoc """
  An app from the catalog, as described by its `app.yml`.

  The app is a folder named after its id, with a `docker-compose.yml` next to
  the manifest. For an app from another source, both are generated when it is
  installed.
  """

  require Logger

  alias Homeyard.Apps.Mounts

  @homeyard_version Mix.Project.config()[:version]

  @enforce_keys [:id, :name, :version, :tagline, :port]
  defstruct [
    :id,
    :name,
    :version,
    :tagline,
    :port,
    :path,
    :compose,
    :original,
    :description,
    :website,
    :setup_url,
    :logo,
    :note,
    :login,
    :gpu,
    :changes_url,
    :requires_homeyard,
    major_steps: false,
    host_network: false,
    variables: %{},
    chosen_folders: %{},
    chosen_ports: %{},
    adopted: nil,
    source: :homeyard,
    categories: [],
    folders: [],
    environment: %{},
    screenshots: []
  ]

  @type id :: String.t()

  @type t :: %__MODULE__{
          id: id(),
          name: String.t(),
          version: String.t(),
          tagline: String.t(),
          port: :inet.port_number() | nil,
          path: Path.t() | nil,
          compose: String.t() | nil,
          original: String.t() | nil,
          variables: map(),
          chosen_folders: Homeyard.Apps.ComposeFile.choices(),
          chosen_ports: Homeyard.Apps.ComposeFile.port_choices(),
          source: :homeyard | :linuxserver | :compose | :adopted,
          adopted: map() | nil,
          categories: [String.t()],
          folders: [Mounts.folder()],
          environment: %{String.t() => map()},
          screenshots: [%{file: String.t(), text: String.t()}],
          setup_url: String.t() | nil,
          changes_url: String.t() | nil,
          requires_homeyard: String.t() | nil,
          major_steps: boolean(),
          host_network: boolean(),
          logo: String.t() | nil,
          note: String.t() | nil,
          # What it uses a graphics card for, when it can
          gpu: String.t() | nil,
          description: String.t() | nil,
          website: String.t() | nil,
          login: %{username: String.t() | nil, password: String.t()} | nil
        }

  @manifest "app.yml"

  def manifest, do: @manifest

  @doc """
  The category of programs with a desktop, instead of a web page.
  """
  def desktop_category, do: "Desktop apps"

  @doc """
  The version of Homeyard itself.
  """
  @spec homeyard_version() :: String.t()
  def homeyard_version, do: @homeyard_version

  @doc """
  Whether this version of Homeyard is new enough for an app.
  """
  @spec supported?(t()) :: boolean()
  def supported?(%{requires_homeyard: nil}), do: true
  def supported?(app), do: Version.compare(@homeyard_version, app.requires_homeyard) != :lt

  @doc """
  What updating an installed app to the one in the catalog would do.

  It is `:blocked` for an app that can't skip a major version, when it would, and
  `:unsupported` when it needs a newer version of Homeyard.
  """
  @spec update(t(), t() | nil) :: :available | :blocked | :unsupported | nil
  def update(_installed, nil), do: nil
  def update(%{version: version}, %{version: version}), do: nil

  # Another package of the same app keeps its data in another way
  def update(%{source: source}, %{source: other}) when source != other, do: nil

  def update(installed, app) do
    with true <- app.major_steps,
         {from, to} when is_integer(from) and is_integer(to) <-
           {major(installed.version), major(app.version)},
         true <- to > from + 1 do
      :blocked
    else
      _ -> if supported?(app), do: :available, else: :unsupported
    end
  end

  defp major(version) do
    case version |> String.trim_leading("v") |> Integer.parse() do
      {major, _rest} -> major
      :error -> nil
    end
  end

  @doc """
  The app's Compose file.
  """
  @spec compose(t()) :: String.t()
  def compose(app) do
    {:ok, compose} = fetch_compose(app)
    compose
  end

  @spec fetch_compose(t()) :: {:ok, String.t()} | {:error, File.posix()}
  def fetch_compose(%__MODULE__{path: nil, compose: compose}), do: {:ok, compose}
  def fetch_compose(%__MODULE__{path: path}), do: File.read(Path.join(path, "docker-compose.yml"))

  @doc """
  A text that is another one when the contents of a screenshot are, so browsers can
  keep it. The version of the app isn't enough, as its screenshots can be replaced.
  """
  @spec screenshot_version(t(), String.t()) :: String.t()
  def screenshot_version(app, file) do
    case File.read(Path.join(app.path, file)) do
      {:ok, image} ->
        :sha256 |> :crypto.hash(image) |> binary_part(0, 8) |> Base.encode16(case: :lower)

      {:error, _reason} ->
        app.version
    end
  end

  @doc """
  Writes the app's Compose file to a folder.
  """
  @spec write_compose!(t(), Path.t()) :: :ok
  def write_compose!(%__MODULE__{path: nil} = app, dir),
    do: write_private!(Path.join(dir, "docker-compose.yml"), app.compose)

  def write_compose!(app, dir), do: copy!(app, dir, "docker-compose.yml")

  @doc """
  Writes a file that can have passwords. Access is restricted before there is
  anything to read.
  """
  @spec write_private!(Path.t(), iodata()) :: :ok
  def write_private!(path, content) do
    File.touch!(path)
    File.chmod!(path, 0o600)
    File.write!(path, content)
  end

  @doc """
  Writes the app's manifest to a folder, for `read/1`.
  """
  @spec write_manifest!(t(), Path.t()) :: :ok
  def write_manifest!(%__MODULE__{path: nil} = app, dir) do
    manifest = app |> Map.from_struct() |> Map.drop([:path, :compose, :original, :variables])

    # The manifest is read as YAML, which JSON is a part of
    File.write!(Path.join(dir, @manifest), Jason.encode!(manifest, pretty: true))
  end

  def write_manifest!(app, dir), do: copy!(app, dir, @manifest)

  defp copy!(app, dir, file), do: File.cp!(Path.join(app.path, file), Path.join(dir, file))

  @doc """
  Reads the apps in the folders of a folder. Invalid ones are logged and left out.
  """
  @spec list(Path.t()) :: [t()]
  def list(dir) do
    for manifest <- Path.wildcard(Path.join([dir, "*", @manifest])),
        path = Path.dirname(manifest),
        app = read_or_log(path),
        do: app
  end

  defp read_or_log(path) do
    case read(path) do
      {:ok, app} ->
        app

      {:error, reason} ->
        Logger.warning("Ignored #{path}: #{reason}")
        nil
    end
  end

  @doc """
  Reads the app in a folder.

  One that needs a newer version of Homeyard can have a manifest that this one doesn't
  understand. It then only has what is needed to show it.
  """
  @spec read(Path.t()) :: {:ok, t()} | {:error, String.t()}
  def read(path) do
    case YamlElixir.read_from_file(Path.join(path, @manifest)) do
      {:ok, manifest} when is_map(manifest) -> new_or_unsupported(manifest, path)
      {:ok, _other} -> {:error, "is not a map"}
      {:error, error} -> {:error, Exception.message(error)}
    end
  end

  defp new_or_unsupported(manifest, path) do
    with {:error, message} <- new(manifest, path) do
      app = %__MODULE__{
        id: manifest["id"],
        name: manifest["name"],
        version: manifest["version"],
        tagline: manifest["tagline"],
        port: nil,
        path: path,
        requires_homeyard: manifest["requires_homeyard"]
      }

      if validate_id(app.id, path) == :ok and
           validate_texts(manifest, ~w(name version tagline)) == :ok and
           validate_version(app.requires_homeyard) == :ok and not supported?(app),
         do: {:ok, app},
         else: {:error, message}
    end
  end

  defp new(manifest, path) do
    with :ok <- validate_id(manifest["id"], path),
         :ok <- validate_version(manifest["requires_homeyard"]),
         :ok <- validate_texts(manifest, ~w(name version tagline)),
         :ok <- validate_port(manifest["port"], manifest["source"]),
         :ok <- validate_adopted(manifest["source"], manifest["adopted"]),
         :ok <- validate_environment(manifest["environment"]),
         :ok <- validate_gpu(manifest["gpu"]),
         {:ok, screenshots} <- screenshots(manifest["screenshots"]),
         {:ok, folders} <- folders(manifest["folders"]),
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
         setup_url: manifest["setup_url"],
         changes_url: manifest["changes_url"],
         requires_homeyard: manifest["requires_homeyard"],
         major_steps: manifest["major_steps"] == true,
         host_network: manifest["host_network"] == true,
         logo: manifest["logo"],
         note: manifest["note"],
         gpu: manifest["gpu"],
         source: source(manifest["source"]),
         categories: manifest["categories"] || [],
         folders: folders,
         environment: manifest["environment"] || %{},
         screenshots: screenshots,
         chosen_folders: manifest["chosen_folders"] || %{},
         chosen_ports: manifest["chosen_ports"] || %{},
         adopted: manifest["adopted"],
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

  defp validate_version(nil), do: :ok

  defp validate_version(version) do
    if is_binary(version) and Version.parse(version) != :error,
      do: :ok,
      else: {:error, "requires_homeyard must be a version, such as \"0.2.0\""}
  end

  defp validate_texts(manifest, keys) do
    case Enum.reject(keys, &(is_binary(manifest[&1]) and manifest[&1] != "")) do
      [] -> :ok
      missing -> {:error, "must have text for #{Enum.join(missing, ", ")}"}
    end
  end

  defp source("linuxserver"), do: :linuxserver
  defp source("compose"), do: :compose
  defp source("adopted"), do: :adopted
  defp source(_other), do: :homeyard

  # The file of the user says which ports it has, if any
  defp validate_port(_port, source) when source in ["compose", "adopted"], do: :ok
  defp validate_port(port, _source) when port in 1024..65_535, do: :ok
  defp validate_port(_port, _source), do: {:error, "port must be from 1024 to 65535"}

  defp validate_adopted("adopted", %{
         "project" => project,
         "dir" => dir,
         "files" => [_ | _],
         "env_files" => env_files
       })
       when is_binary(project) and is_binary(dir) and is_list(env_files),
       do: :ok

  defp validate_adopted("adopted", _adopted), do: {:error, "must say where its files are"}
  defp validate_adopted(_source, _adopted), do: :ok

  defp validate_environment(nil), do: :ok

  defp validate_environment(%{} = environment) do
    valid? =
      Enum.all?(environment, fn {name, about} ->
        to_string(name) =~ ~r/\A[A-Za-z_][A-Za-z0-9_]*\z/ and is_map(about)
      end)

    if valid?, do: :ok, else: {:error, "environment must describe each variable"}
  end

  defp validate_environment(_environment), do: {:error, "environment must be a map"}

  defp validate_gpu(gpu) when is_nil(gpu) or (is_binary(gpu) and gpu != ""), do: :ok
  defp validate_gpu(_gpu), do: {:error, "gpu must be a text that says what it is used for"}

  defp screenshots(nil), do: {:ok, []}

  # The text is for those who can't see it
  defp screenshots(screenshots) when is_list(screenshots) do
    valid? =
      Enum.all?(screenshots, fn screenshot ->
        is_map(screenshot) and is_binary(screenshot["text"]) and is_binary(screenshot["file"]) and
          screenshot["file"] =~ ~r/\A[\w-]+\.(webp|png|jpg)\z/
      end)

    if valid?,
      do: {:ok, Enum.map(screenshots, &%{file: &1["file"], text: &1["text"]})},
      else: {:error, "each of the screenshots must have a file and a text"}
  end

  defp screenshots(_screenshots), do: {:error, "screenshots must be a list"}

  defp folders(nil), do: {:ok, []}

  defp folders(folders) when is_list(folders) do
    read = Enum.map(folders, &Mounts.folder/1)

    if :error in read,
      do: {:error, "each of the folders must have a path, such as /data"},
      else: {:ok, Enum.map(read, fn {:ok, folder} -> folder end)}
  end

  defp folders(_folders), do: {:error, "folders must be a list"}

  defp login(nil), do: {:ok, nil}

  # Some apps only ask for a password
  defp login(%{"password" => password} = login) when is_binary(password),
    do: {:ok, %{username: login["username"], password: password}}

  defp login(_login), do: {:error, "login must have a password"}
end
