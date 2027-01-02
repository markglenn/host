defmodule HomeyardWeb.AppPage do
  @moduledoc """
  What the page of an app has apart from its containers and settings: updates, backups,
  its login, its widgets, and uninstalling it.

  Manage has all of this for an app that is installed. The store uses it for the
  backups of one that isn't. Both call `mount/1`, which also handles the events, and
  `load/3` for the app that is shown. Errors are put in the `errors` of the page, by
  the id of the app.
  """
  use HomeyardWeb, :html

  import HomeyardWeb.ContainerLive.Components,
    only: [format_bytes: 1, only_on_server?: 2, server_url: 2]

  import Phoenix.LiveView

  alias Homeyard.Apps
  alias Homeyard.Apps.Adopted
  alias Homeyard.Apps.Backup
  alias Homeyard.Containers.Container
  alias Homeyard.Home
  alias Homeyard.Widgets
  alias HomeyardWeb.HomeLive.WidgetForm
  alias Phoenix.LiveView.Socket

  @empty %{
    id: nil,
    backups: [],
    # The result of `Adopted.list_changed/1`, once it is known
    changed: nil,
    confirm_uninstall: false,
    # The backup to go back to
    confirm_restore: nil,
    show_password: false,
    # Those that can be offered
    widgets: [],
    # The one that is being added, and the one that was
    widget: nil,
    widget_added: nil
  }

  @spec mount(Socket.t()) :: Socket.t()
  def mount(socket) do
    socket
    |> assign(:page, @empty)
    |> attach_hook(:app_page, :handle_event, &handle_event/3)
    |> attach_hook(:app_page, :handle_info, &handle_info/2)
    |> attach_hook(:app_page, :handle_async, &handle_async/3)
  end

  @doc """
  Shows an app, or looks again at what there is for it. What was opened on the page
  stays open when it is the same one. The `app` is `nil` when it isn't installed.
  """
  @spec load(Socket.t(), Apps.App.id() | nil, Apps.App.t() | nil) :: Socket.t()
  def load(socket, id, app) do
    page = if socket.assigns.page.id == id, do: socket.assigns.page, else: @empty

    socket
    |> assign(:page, %{
      page
      | id: id,
        backups: if(id, do: Apps.list_backups(id), else: []),
        widgets: if(app, do: Widgets.for_app(id), else: [])
    })
    |> load_changed(app)
  end

  # Compose has to read the files for this
  defp load_changed(socket, app) do
    socket = socket |> cancel_async(:changed) |> put(changed: nil)

    if app && app.source == :adopted && connected?(socket),
      do: start_async(socket, :changed, fn -> Adopted.list_changed(app) end),
      else: socket
  end

  @doc """
  The container of an app that is opened, if it has any.
  """
  @spec main_container([Container.t()], Apps.App.t()) :: Container.t() | nil
  def main_container(containers, app) do
    project = Apps.project(app)
    all = Enum.filter(containers, &(&1.compose_project == project))
    shown = Enum.reject(all, &Container.helper?/1)

    # Those of others have no label that says which one is opened
    Enum.find(shown, List.first(shown), &Container.web_port/1) || List.first(all)
  end

  defp handle_event("update", %{"id" => id} = params, socket),
    do: {:halt, run(socket, id, &Apps.update(&1, backup: backup?(params)))}

  defp handle_event("update-images", %{"id" => id} = params, socket),
    do: {:halt, run(socket, id, &Apps.update_images(&1, backup: backup?(params)))}

  defp handle_event("update-adopted", %{"id" => id}, socket),
    do: {:halt, run(socket, id, &Adopted.change/1)}

  # Only this app. The settings have the choice for all of them
  defp handle_event("allow-access", %{"id" => id}, socket),
    do: {:halt, run(socket, id, &Apps.apply_access(&1, "0.0.0.0"))}

  defp handle_event("confirm-uninstall", _params, socket),
    do: {:halt, put(socket, confirm_uninstall: true)}

  defp handle_event("cancel-uninstall", _params, socket),
    do: {:halt, put(socket, confirm_uninstall: false)}

  defp handle_event("uninstall", %{"id" => id, "data" => data}, socket)
       when data in ["keep", "delete"] do
    {:halt,
     socket
     |> put(confirm_uninstall: false)
     |> run(id, &Apps.uninstall(&1, delete_data: data == "delete"))}
  end

  defp handle_event("release", %{"id" => id}, socket) do
    case Adopted.release(id) do
      :ok -> {:halt, push_navigate(socket, to: ~p"/manage")}
      error -> {:halt, run(socket, id, fn _id -> error end)}
    end
  end

  defp handle_event("backup", %{"id" => id}, socket),
    do: {:halt, run(socket, id, &Apps.backup/1)}

  defp handle_event("confirm-restore", %{"backup" => backup}, socket),
    do: {:halt, put(socket, confirm_restore: backup)}

  defp handle_event("cancel-restore", _params, socket),
    do: {:halt, put(socket, confirm_restore: nil)}

  defp handle_event("restore", %{"id" => id, "backup" => backup}, socket) do
    {:halt,
     socket
     |> put(confirm_restore: nil)
     |> run(id, &Apps.restore(&1, backup))
     |> put(backups: Apps.list_backups(id))}
  end

  defp handle_event("delete-backup", %{"id" => id, "backup" => backup}, socket) do
    Apps.delete_backup(id, backup)
    {:halt, put(socket, backups: Apps.list_backups(id))}
  end

  defp handle_event("show-password", _params, socket),
    do: {:halt, put(socket, show_password: true)}

  defp handle_event("add-widget", %{"kind" => kind}, socket),
    do: {:halt, put(socket, widget: kind)}

  defp handle_event("close-widget-form", _params, socket),
    do: {:halt, put(socket, widget: nil)}

  defp handle_event(_event, _params, socket), do: {:cont, socket}

  defp handle_info({:widget_saved, id}, %{assigns: %{page: page}} = socket) do
    Home.add(id)

    {:halt,
     put(socket, widget: nil, widget_added: Widgets.get(id), widgets: Widgets.for_app(page.id))}
  end

  defp handle_info(_message, socket), do: {:cont, socket}

  defp handle_async(:changed, {:ok, result}, socket), do: {:halt, put(socket, changed: result)}
  defp handle_async(:changed, {:exit, _reason}, socket), do: {:halt, socket}
  defp handle_async(_name, _result, socket), do: {:cont, socket}

  defp backup?(params), do: params["backup"] != "false"

  defp put(socket, changes), do: update(socket, :page, &Map.merge(&1, Map.new(changes)))

  defp run(socket, id, change) do
    socket = update(socket, :errors, &Map.delete(&1, id))

    case change.(id) do
      :ok ->
        socket

      {:error, message} when is_binary(message) ->
        update(socket, :errors, &Map.put(&1, id, message))

      # The page was out of date, such as when another one was used to change it
      {:error, _reason} ->
        send(self(), :catalog_changed)
        socket
    end
  end

  attr :app, Apps.App, required: true, doc: "as it is installed"
  attr :operation, :any, required: true
  attr :update, :any, required: true, doc: "that of `Apps.list_updates/0`"
  attr :image_updates, :list, required: true
  attr :page, :map, required: true

  @doc "Updates the app, when there is something to update to."
  def update_card(assigns) do
    ~H"""
    <section
      :if={@update && !@operation}
      id="update"
      class="card flex flex-wrap items-center gap-x-5 gap-y-3 px-5 py-4"
    >
      <% {status, new} = @update %>
      <div class="min-w-0 flex-[1_1_300px]">
        <h2 class="font-semibold">Version {new.version} is available</h2>
        <p :if={status == :available} class="mt-1 max-w-[70ch] text-soft">
          Your settings, folders and data are kept. {@app.name} stops while Homeyard makes a backup first, and goes back to version {@app.version} if the new one doesn't start.
          <span :for={{_target, path} <- Apps.connected_data(@app)}>
            The files in {path} aren't in that backup.
          </span>
        </p>
        <p :if={status == :blocked} class="mt-1 max-w-[70ch] text-soft">
          You have version {@app.version}. {@app.name} can't skip a major version, so the
          store can't update it.
        </p>
        <p :if={status == :unsupported} class="mt-1 max-w-[70ch] text-soft">
          It needs version {new.requires_homeyard} of Homeyard or newer, so update Homeyard first.
        </p>
        <a
          :if={new.changes_url}
          href={new.changes_url}
          target="_blank"
          rel="noopener"
          class="mt-1 inline-flex min-h-[32px] items-center underline"
        >
          What's new
        </a>
      </div>
      <div :if={status == :available} class="flex flex-col items-center gap-1">
        <.button type="button" phx-click="update" phx-value-id={@app.id}>Update</.button>
        <button
          type="button"
          phx-click="update"
          phx-value-id={@app.id}
          phx-value-backup="false"
          data-confirm={"Update without a backup? If the new version doesn't work, #{@app.name} may not be able to read its data anymore."}
          class="min-h-[32px] text-sm text-soft underline underline-offset-4"
        >
          Skip the backup
        </button>
      </div>
    </section>

    <section
      :if={@app.source == :compose && @image_updates != [] && !@operation}
      id="update"
      class="card flex flex-wrap items-center gap-x-5 gap-y-3 px-5 py-4"
    >
      <div class="min-w-0 flex-[1_1_300px]">
        <h2 class="font-semibold">Update available</h2>
        <.image_updates updates={@image_updates} edit={~p"/store/#{@app.id}/edit"} />
        <p :if={Enum.any?(@image_updates, & &1.moved)} class="mt-1 max-w-[70ch] text-soft">
          Updating downloads the newest images for the versions in the Compose file. {@app.name} stops while Homeyard makes a backup first, and goes back to that if it doesn't start.
        </p>
      </div>
      <div :if={Enum.any?(@image_updates, & &1.moved)} class="flex flex-col items-center gap-1">
        <.button type="button" phx-click="update-images" phx-value-id={@app.id}>Update</.button>
        <button
          type="button"
          phx-click="update-images"
          phx-value-id={@app.id}
          phx-value-backup="false"
          data-confirm={"Update without a backup? If the new version doesn't work, #{@app.name} may not be able to read its data anymore."}
          class="min-h-[32px] text-sm text-soft underline underline-offset-4"
        >
          Skip the backup
        </button>
      </div>
    </section>

    <section
      :if={@app.source == :adopted && !@operation}
      id="update"
      class="card flex flex-wrap items-center gap-x-5 gap-y-3 px-5 py-4"
    >
      <div class="min-w-0 flex-[1_1_300px]">
        <h2 class="font-semibold">
          {if @image_updates == [], do: "Update", else: "Update available"}
        </h2>
        <.image_updates updates={@image_updates} edit={~p"/store/#{@app.id}/files"} />
        <p class="mt-1 max-w-[70ch] text-soft">
          Downloads the newest images for the versions in the Compose file, and restarts what changed.
        </p>
        <p :if={match?({:ok, [_ | _]}, @page.changed)} class="mt-1 max-w-[70ch]">
          The files aren't the same as when it was started. Updating also applies that to {@page.changed
          |> elem(1)
          |> Enum.join(", ")}.
        </p>
        <p
          :if={match?({:error, _}, @page.changed)}
          class="mt-1 max-w-[70ch] text-warn [overflow-wrap:anywhere]"
        >
          {elem(@page.changed, 1)}
        </p>
      </div>
      <.button type="button" phx-click="update-adopted" phx-value-id={@app.id}>Update</.button>
    </section>
    """
  end

  attr :updates, :list, required: true, doc: "those of `ImageUpdates.list/0`"
  attr :edit, :string, required: true, doc: "where the Compose file can be changed"

  defp image_updates(assigns) do
    ~H"""
    <ul :if={@updates != []} id="image-updates" class="my-2 max-w-[70ch] space-y-2">
      <li :for={update <- @updates} class="[overflow-wrap:anywhere]">
        <span class="block font-mono text-sm">{update.image}</span>
        <span :if={update.moved}>There is a newer image of this.</span>
        <span :if={update.version}>
          Version {update.version} is out.
          <span :if={update.major}>It is a big step, so read what changed first.</span>
          <.link navigate={@edit} class="whitespace-nowrap underline">Change the file</.link>
        </span>
        <a
          :if={update.changes_url}
          href={update.changes_url}
          target="_blank"
          rel="noopener"
          class="ml-1 whitespace-nowrap underline"
        >
          What's new
        </a>
      </li>
    </ul>
    """
  end

  attr :app, :any, required: true, doc: "`nil` for a container without one"
  attr :container, :any, required: true, doc: "the one that is opened, if it is there"
  attr :operation, :any, required: true
  attr :host, :string, required: true

  @doc "Says why there is no button to open the app, when it only opens on the server."
  def access_card(assigns) do
    ~H"""
    <section
      :if={@container && !@operation && only_on_server?(@container, @host)}
      id="access"
      class="card flex flex-wrap items-center gap-x-5 gap-y-3 px-5 py-4"
    >
      <% name = if @app, do: @app.name, else: @container.name %>
      <% allow? = @app != nil and Apps.can_allow_access?(@app) %>
      <div class="min-w-0 flex-[1_1_300px]">
        <h2 class="font-semibold">{name} only opens on the server itself</h2>
        <p class="mt-1 max-w-[70ch] text-soft">
          On the server, it is at <span class="font-mono text-sm">{server_url(@container, @host)}</span>.
          <span :if={allow?}>
            You can open it to every device on your network, which restarts it. Some apps let the
            first visitor create the account, so set it up right away.
          </span>
          <span :if={!allow?}>
            To open it from other devices, change the address of its port where it was set up, such
            as in its Compose file.
          </span>
        </p>
      </div>
      <.button :if={allow?} type="button" phx-click="allow-access" phx-value-id={@app.id}>
        Allow my network
      </.button>
    </section>
    """
  end

  attr :app, Apps.App, required: true
  attr :page, :map, required: true

  @doc "The username and password that the app was set up with."
  def login(assigns) do
    ~H"""
    <section :if={login = Apps.login(@app)} class="card px-5 py-4">
      <h2 class="font-semibold">Sign in to {@app.name}</h2>
      <dl class="mt-2 grid grid-cols-[auto_1fr] items-center gap-x-5 gap-y-1">
        <dt :if={login.username != ""} class="text-soft">Username</dt>
        <dd :if={login.username != ""} class="font-mono text-sm">{login.username}</dd>
        <dt class="text-soft">Password</dt>
        <dd class="font-mono text-sm [overflow-wrap:anywhere]">
          <span :if={@page.show_password}>{login.password}</span>
          <button
            :if={!@page.show_password}
            type="button"
            phx-click="show-password"
            class="min-h-[44px] font-sans font-medium underline"
          >
            Show
          </button>
        </dd>
      </dl>
    </section>
    """
  end

  attr :app, Apps.App, required: true
  attr :page, :map, required: true

  @doc "Offers the widgets of the app for the home screen."
  def widgets(assigns) do
    ~H"""
    <section :if={@page.widgets != [] or @page.widget_added} id="widgets" class="card px-5 py-4">
      <h2 class="font-semibold">{@app.name} on your home screen</h2>
      <p :if={@page.widget_added} role="status" class="mt-1">
        {@page.widget_added.title} is on your <.link navigate={~p"/"} class="underline">home screen</.link>.
      </p>
      <ul :if={@page.widgets != []} class="mt-2 divide-y divide-ink/10">
        <li :for={widget <- @page.widgets} class="flex flex-wrap items-center gap-x-5 gap-y-1 py-2">
          <div class="min-w-0 flex-[1_1_300px]">
            <p class="font-medium">{widget.name}</p>
            <p class="text-sm text-soft">{widget.description}</p>
          </div>
          <.button
            type="button"
            variant="secondary"
            phx-click="add-widget"
            phx-value-kind={widget.id}
            aria-label={"Add the widget #{widget.name}"}
          >
            Add widget
          </.button>
        </li>
      </ul>
    </section>
    """
  end

  attr :page, :map, required: true
  attr :container, :any, required: true, doc: "the one that is opened, if it is there"
  attr :host, :string, required: true

  def widget_form(assigns) do
    ~H"""
    <.live_component
      :if={@page.widget}
      module={WidgetForm}
      id="widget-form"
      instance={nil}
      kind={@page.widget}
      url={@container && server_url(@container, @host)}
    />
    """
  end

  attr :app, Apps.App, required: true
  attr :installed?, :boolean, required: true
  attr :operation, :any, required: true
  attr :page, :map, required: true
  attr :class, :string, default: "card px-5 py-4"

  def backups(assigns) do
    ~H"""
    <section :if={@installed? || @page.backups != []} id="backups" class={@class}>
      <div class="flex flex-wrap items-center gap-x-5 gap-y-3">
        <div class="min-w-0 flex-[1_1_300px]">
          <h2 class="font-semibold">Backups</h2>
          <p class="mt-1 max-w-[70ch] text-soft">
            A backup has the data, settings and version of {@app.name}. {@app.name} stops while one is made.
            <span :if={@app.folders != []}>
              Folders that you connected aren't in it, so back those up yourself.
            </span>
            <span :if={@app.source == :compose}>
              Folders elsewhere on this machine aren't in it.
            </span>
          </p>
        </div>
        <.button
          :if={@installed? && !@operation}
          type="button"
          variant="secondary"
          phx-click="backup"
          phx-value-id={@app.id}
        >
          Back up now
        </.button>
      </div>
      <ul :if={@page.backups != []} class="mt-3 divide-y divide-ink/10">
        <li :for={backup <- @page.backups} id={"backup-#{backup.id}"} class="py-2">
          <div class="flex flex-wrap items-center gap-x-5 gap-y-1">
            <div class="min-w-0 flex-[1_1_240px]">
              <time
                id={"backup-time-#{backup.id}"}
                phx-hook="LocalTimeHook"
                phx-update="ignore"
                datetime={DateTime.to_iso8601(backup.made_at)}
              >
                {Calendar.strftime(backup.made_at, "%Y-%m-%d %H:%M UTC")}
              </time>
              <p class="text-sm text-soft">
                Version {backup.version}, {backup_size(backup)}{backup_reason(backup.kind)}
              </p>
            </div>
            <span :if={!@operation && @page.confirm_restore != backup.id} class="flex gap-2">
              <.button
                type="button"
                variant="secondary"
                phx-click="confirm-restore"
                phx-value-backup={backup.id}
              >
                Restore
              </.button>
              <.button
                type="button"
                variant="secondary"
                phx-click="delete-backup"
                phx-value-id={@app.id}
                phx-value-backup={backup.id}
                data-confirm="Delete this backup? It can't be brought back."
              >
                Delete
              </.button>
            </span>
          </div>
          <div :if={!@operation && @page.confirm_restore == backup.id} class="pb-2 pt-1">
            <p class="max-w-[70ch]">
              <%= if @installed? do %>
                {@app.name} goes back to how it was then. What changed since is replaced, but is backed up first.
              <% else %>
                {@app.name} is installed again, as it was then.
              <% end %>
            </p>
            <div class="mt-3 flex flex-wrap gap-2">
              <.button
                type="button"
                phx-click="restore"
                phx-value-id={@app.id}
                phx-value-backup={backup.id}
              >
                Restore this backup
              </.button>
              <.button type="button" variant="secondary" phx-click="cancel-restore">Cancel</.button>
            </div>
          </div>
        </li>
      </ul>
    </section>
    """
  end

  attr :app, Apps.App, required: true

  def about(assigns) do
    ~H"""
    <p :if={@app.description} class="max-w-[70ch] text-base">{@app.description}</p>
    <p class="text-soft">
      Version {@app.version}
      <a
        :if={@app.website}
        href={@app.website}
        target="_blank"
        rel="noopener"
        class="ml-4 underline"
      >
        Website
      </a>
      <a
        :if={@app.setup_url}
        href={@app.setup_url}
        target="_blank"
        rel="noopener"
        class="ml-4 underline"
      >
        Setup instructions
      </a>
      <span :if={name = source_name(@app)} class="ml-4">Packaged by {name}</span>
    </p>
    """
  end

  attr :app, Apps.App, required: true
  attr :operation, :any, required: true
  attr :page, :map, required: true

  @doc "Uninstalls the app, or stops managing one that Homeyard didn't install."
  def remove(assigns) do
    ~H"""
    <section
      :if={@app.source != :adopted && !@page.confirm_uninstall && !@operation}
      id="uninstall"
      class="card flex flex-wrap items-center gap-x-5 gap-y-3 px-5 py-4"
    >
      <div class="min-w-0 flex-[1_1_300px]">
        <h2 class="font-semibold">Uninstall</h2>
        <p class="mt-1 max-w-[70ch] text-soft">
          You can keep the data of {@app.name}, for when you install it again.
        </p>
      </div>
      <.button type="button" variant="secondary" phx-click="confirm-uninstall">
        Uninstall
      </.button>
    </section>

    <section
      :if={@app.source != :adopted && @page.confirm_uninstall && !@operation}
      aria-label={"Uninstall #{@app.name}"}
      class="card px-5 py-4"
    >
      <h2 class="font-semibold">Uninstall {@app.name}?</h2>
      <p class="mt-1 text-soft">
        If you keep its data, it is there again when you reinstall the app. Deleted data is gone, except for what is in its backups.
        Those are kept, and folders that you connected are never deleted.
      </p>
      <div class="mt-4 flex flex-wrap gap-2">
        <.button type="button" phx-click="uninstall" phx-value-id={@app.id} phx-value-data="keep">
          Uninstall and keep data
        </.button>
        <.button
          type="button"
          variant="secondary"
          class="text-warn"
          phx-click="uninstall"
          phx-value-id={@app.id}
          phx-value-data="delete"
        >
          Uninstall and delete data
        </.button>
        <.button type="button" variant="secondary" phx-click="cancel-uninstall">Cancel</.button>
      </div>
    </section>

    <section
      :if={@app.source == :adopted && !@operation}
      id="release"
      class="card flex flex-wrap items-center gap-x-5 gap-y-3 px-5 py-4"
    >
      <div class="min-w-0 flex-[1_1_300px]">
        <h2 class="font-semibold">Stop managing</h2>
        <p class="mt-1 max-w-[70ch] text-soft">
          {@app.name} keeps running, and its files stay as they are. You can adopt it again later.
        </p>
      </div>
      <.button type="button" variant="secondary" phx-click="release" phx-value-id={@app.id}>
        Stop managing
      </.button>
    </section>
    """
  end

  def source_name(%{source: :homeyard}), do: "Homeyard"
  def source_name(%{source: :linuxserver}), do: "LinuxServer.io"
  def source_name(_app), do: nil

  defp backup_reason(:restore), do: ", made before restoring"
  defp backup_reason(:update), do: ", made before updating"
  defp backup_reason(:edit), do: ", made before editing"
  defp backup_reason(:manual), do: nil

  defp backup_size(backup) do
    case Backup.size(backup) do
      size when size < 1_000_000 -> "less than 1 MB"
      size -> format_bytes(size)
    end
  end
end
