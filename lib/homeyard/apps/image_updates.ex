defmodule Homeyard.Apps.ImageUpdates do
  @moduledoc """
  Looks for newer images of the apps that aren't from the store: those of a Compose
  file, and adopted ones.

  There are two kinds. A tag such as `latest` or `18` can be for another image than
  the one that is used, so downloading it again is enough. And when a tag is of one
  version, such as `1.2.3`, there can be a tag of a newer one. That needs a change
  to the Compose file, which is left to the user.

  Registries limit how often they can be asked, so that is done about once a day for
  each image. They are asked one image at a time with a pause in between, and at
  another time each day, so the questions are spread out. The answers are kept on disk. Comparing them with the images that are used
  only needs Docker, and is done again whenever something changed.
  """
  use GenServer

  require Logger

  alias Homeyard.Apps
  alias Homeyard.Apps.ImageVersion
  alias Homeyard.Containers
  alias Homeyard.Docker.Client
  alias Homeyard.Docker.Registry

  @check_every :timer.hours(1)
  @check_soon :timer.seconds(5)
  # Between two images of the same registry
  @pause :timer.seconds(15)

  # In seconds
  @ask_after 24 * 60 * 60
  # Up to this much earlier or later
  @spread 4 * 60 * 60
  @retry_after 60 * 60
  @limited_after 6 * 60 * 60
  # Also when the user asks for it
  @ask_at_most 10 * 60

  @type update :: %{
          image: String.t(),
          moved: boolean(),
          version: String.t() | nil,
          major: boolean(),
          changes_url: String.t() | nil
        }

  def start_link(opts),
    do: GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))

  @doc """
  The updates that were found, for the apps that have any.
  """
  @spec list(GenServer.server()) :: %{Apps.App.id() => [update()]}
  def list(server \\ __MODULE__) do
    GenServer.call(server, :list)
  catch
    # The store also works without
    :exit, _reason -> %{}
  end

  @doc """
  Looks for updates now, and waits until that is done.
  """
  @spec check(GenServer.server()) :: :ok
  def check(server \\ __MODULE__) do
    GenServer.call(server, :check, :infinity)
  catch
    :exit, _reason -> :ok
  end

  @impl true
  def init(opts) do
    state = %{
      path: opts[:path] || Path.join(config(:data_dir), ".images.json"),
      answers: %{},
      updates: %{},
      task: nil,
      timer: nil,
      # Whether the timer is for something that changed
      soon: false,
      waiting: []
    }

    if config(:image_updates) do
      Apps.subscribe()
      Phoenix.PubSub.subscribe(Homeyard.PubSub, "containers:status")
      send(self(), :check)
    end

    {:ok, %{state | answers: read_answers(state.path)}}
  end

  @impl true
  def handle_call(:list, _from, state), do: {:reply, state.updates, state}

  def handle_call(:check, from, %{task: nil} = state),
    do: {:noreply, start_check(%{state | waiting: [from | state.waiting]}, @ask_at_most)}

  def handle_call(:check, from, state),
    do: {:noreply, %{state | waiting: [from | state.waiting]}}

  @impl true
  def handle_info(:check, %{task: nil} = state),
    do: {:noreply, start_check(%{state | soon: false}, nil)}

  def handle_info(:check, state), do: {:noreply, soon(%{state | soon: false})}

  def handle_info({ref, {updates, answers, more?}}, %{task: %{ref: ref}} = state) do
    Process.demonitor(ref, [:flush])
    if answers != state.answers, do: write_answers(state.path, answers)
    if updates != state.updates, do: Apps.broadcast(:catalog_changed)
    next = if more?, do: @pause, else: @check_every
    {:noreply, checked(%{state | updates: updates, answers: answers}, next)}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, %{task: %{ref: ref}} = state) do
    Logger.warning("Failed to look for newer images: #{inspect(reason)}")
    {:noreply, checked(state)}
  end

  # Something changed, often in several steps
  def handle_info({:app_finished, _id, _action, _result}, state), do: {:noreply, soon(state)}
  def handle_info(:catalog_changed, state), do: {:noreply, soon(state)}
  def handle_info(:containers_refresh, state), do: {:noreply, soon(state)}
  def handle_info({:container_status_update, _update}, state), do: {:noreply, soon(state)}
  def handle_info(_message, state), do: {:noreply, state}

  # Not done in this process, as the store would have to wait for it
  defp start_check(state, at_most) do
    answers = state.answers
    updates = state.updates

    task =
      Task.Supervisor.async_nolink(Apps.TaskSupervisor, fn ->
        find(answers, updates, at_most)
      end)

    %{state | task: task}
  end

  defp checked(state, next \\ @check_every) do
    for from <- state.waiting, do: GenServer.reply(from, :ok)
    state = %{state | task: nil, waiting: []}

    if state.soon or not config(:image_updates), do: state, else: schedule(state, next)
  end

  # Not postponed each time, as a container that keeps restarting never stops changing
  defp soon(%{soon: true} = state), do: state
  defp soon(state), do: schedule(%{state | soon: true}, @check_soon)

  defp schedule(state, time) do
    if state.timer, do: Process.cancel_timer(state.timer)
    %{state | timer: Process.send_after(self(), :check, time)}
  end

  defp find(answers, previous, at_most) do
    case Containers.fetch_containers() do
      {:ok, containers} ->
        apps =
          for app <-
                Enum.filter(Apps.list_installed(), &(&1.source == :compose)) ++
                  Apps.list_adopted(),
              into: %{},
              do: {app.id, used_images(containers, Apps.project(app))}

        refs = for {_id, images} <- apps, image <- images, uniq: true, do: image.name
        now = System.os_time(:second)
        answers = answers |> Map.take(refs) |> ask(refs, now, at_most)
        more? = Enum.any?(refs, &ask?(answers[&1], now, nil))

        updates =
          for {id, images} <- apps,
              updates = Enum.flat_map(images, &update(&1, answers[&1.name])),
              updates != [],
              into: %{},
              do: {id, updates |> Enum.sort_by(& &1.moved, :desc) |> Enum.uniq_by(& &1.image)}

        {updates, answers, more?}

      # Docker is restarting, for example
      {:error, _reason} ->
        {previous, answers, false}
    end
  end

  # An image that was built here isn't in a registry
  defp used_images(containers, project) do
    for container <- containers,
        container.compose_project == project,
        {:ok, %{"Config" => %{"Image" => name}, "Image" => id}} <-
          [Client.get_container(container.id)],
        {:ok, ref} <- [Registry.parse(name)],
        {:ok, %{"RepoDigests" => [_ | _] = digests} = image} <- [Client.get_image(id)] do
      %{
        name: name,
        ref: ref,
        digests: Enum.map(digests, &(&1 |> String.split("@") |> List.last())),
        changes_url: changes_url(image["Config"]["Labels"])
      }
    end
  end

  # Most images say where their source is
  defp changes_url(%{"org.opencontainers.image.source" => source}) when is_binary(source) do
    case Regex.run(~r{\Ahttps://github\.com/([\w.-]+)/([\w.-]+)}, source) do
      [_, owner, repo] ->
        "https://github.com/#{owner}/#{String.replace_suffix(repo, ".git", "")}/releases"

      nil ->
        nil
    end
  end

  defp changes_url(_labels), do: nil

  defp update(_image, nil), do: []

  defp update(image, answer) do
    moved =
      not image.ref.pinned and answer["digest"] != nil and
        answer["digest"] not in image.digests

    version = answer["version"]

    if moved or version do
      [
        %{
          image: image.name,
          moved: moved,
          version: version,
          major: version != nil and ImageVersion.major?(image.ref.tag, version),
          changes_url: image.changes_url
        }
      ]
    else
      []
    end
  end

  # Only one image of each registry at a time, unless the user waits for it
  defp ask(answers, names, now, at_most) do
    count = if at_most, do: :all, else: 1

    names
    |> Enum.filter(&ask?(answers[&1], now, at_most))
    |> Enum.map(fn name ->
      {:ok, ref} = Registry.parse(name)
      {name, ref}
    end)
    |> Enum.group_by(fn {_name, ref} -> ref.host end)
    |> Task.async_stream(
      fn {host, images} -> ask_registry(host, images, count, answers, now) end,
      timeout: :infinity
    )
    |> Enum.reduce(answers, fn {:ok, new}, answers -> Map.merge(answers, new) end)
  end

  defp ask?(nil, _now, _at_most), do: true
  defp ask?(answer, now, nil), do: now >= answer["next"]
  # One that says it is too much is also left alone then
  defp ask?(%{"limited" => true} = answer, now, _at_most), do: now >= answer["next"]
  defp ask?(answer, now, at_most), do: now >= answer["asked"] + at_most

  defp ask_registry(host, images, count, answers, now) do
    {asked, later} = if count == :all, do: {images, []}, else: Enum.split(images, count)

    {new, limited?} =
      Enum.map_reduce(asked, false, fn {name, ref}, limited? ->
        result = if limited?, do: {:error, :rate_limited}, else: ask_image(ref)

        if result == {:error, :rate_limited} and not limited?,
          do: Logger.warning("#{host} was asked too often. Homeyard looks for newer images later")

        {{name, answer(result, answers[name], now)}, result == {:error, :rate_limited}}
      end)

    # A registry that says it is too much isn't asked for its other images either
    skipped =
      if limited?,
        do:
          for(
            {name, _ref} <- later,
            do: {name, answer({:error, :rate_limited}, answers[name], now)}
          ),
        else: []

    Map.new(new ++ skipped)
  end

  defp ask_image(ref) do
    with {:ok, digest} <- if(ref.pinned, do: {:ok, nil}, else: Registry.digest(ref)),
         {:ok, version} <- newest(ref),
         do: {:ok, %{"digest" => digest, "version" => version}}
  end

  defp newest(ref) do
    if ImageVersion.version?(ref.tag) do
      case Registry.tags(ref) do
        {:ok, tags} -> {:ok, ImageVersion.newest(ref.repo, ref.tag, tags)}
        {:error, :too_many} -> {:ok, nil}
        error -> error
      end
    else
      {:ok, nil}
    end
  end

  defp answer({:ok, answer}, _previous, now),
    do: Map.merge(answer, %{"asked" => now, "next" => now + tomorrow()})

  # What was known before is still true
  defp answer({:error, reason}, previous, now) do
    wait =
      case reason do
        :rate_limited -> @limited_after
        :unavailable -> @retry_after
        :not_found -> tomorrow()
      end

    Map.merge(
      previous || %{},
      %{"asked" => now, "next" => now + wait, "limited" => reason == :rate_limited}
    )
  end

  defp tomorrow, do: @ask_after + Enum.random(-@spread..@spread)

  defp read_answers(path) do
    with {:ok, json} <- File.read(path),
         {:ok, %{} = answers} <- Jason.decode(json) do
      Map.filter(answers, fn {_name, answer} ->
        match?(
          %{"asked" => asked, "next" => next} when is_integer(asked) and is_integer(next),
          answer
        )
      end)
    else
      _ -> %{}
    end
  end

  defp write_answers(path, answers) do
    File.mkdir_p!(Path.dirname(path))
    File.write!(path <> ".new", Jason.encode!(answers))
    File.rename!(path <> ".new", path)
  end

  defp config(key), do: Application.fetch_env!(:homeyard, Apps)[key]
end
