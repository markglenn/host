defmodule HomeyardWeb.PasskeySettings do
  @moduledoc """
  The part of the settings with the passkeys.

  Making one takes two steps: the password, so nobody can do it in a browser that was
  left open, and then a button for the browser, as some only ask after a click.
  """
  use HomeyardWeb, :live_component

  alias Homeyard.Login
  alias Homeyard.Login.Passkey

  @impl true
  def mount(socket), do: {:ok, reset(socket)}

  # The origin is nil when this page can't have passkeys
  @impl true
  def update(assigns, socket),
    do: {:ok, socket |> assign(Map.take(assigns, [:id, :login_id, :origin])) |> load()}

  defp load(socket) do
    assign(socket,
      passkeys: Passkey.list(),
      used: Login.passkey_id(socket.assigns.login_id),
      host: socket.assigns.origin && URI.parse(socket.assigns.origin).host
    )
  end

  defp reset(socket),
    do: assign(socket, step: nil, name: "", challenge: nil, options: nil, error: nil)

  @impl true
  def handle_event("start", _params, socket),
    do: {:noreply, socket |> reset() |> assign(:step, :password)}

  def handle_event("cancel", _params, socket), do: {:noreply, reset(socket)}

  def handle_event("confirm", %{"name" => name, "password" => password}, socket) do
    with origin when is_binary(origin) <- socket.assigns.origin,
         {:ok, name} <- Passkey.check_name(name),
         :ok <- Login.confirm(socket.assigns.login_id, password) do
      {challenge, options} = Passkey.new(origin)

      {:noreply,
       assign(socket,
         step: :create,
         name: name,
         challenge: challenge,
         options: options,
         error: nil
       )}
    else
      nil -> {:noreply, reset(socket)}
      {:error, message} -> {:noreply, assign(socket, name: name, error: message)}
    end
  end

  def handle_event("created", response, %{assigns: %{step: :create}} = socket) do
    case Passkey.add(socket.assigns.name, response, socket.assigns.challenge) do
      :ok ->
        {:noreply, socket |> reset() |> load()}

      {:error, message} ->
        {:noreply, socket |> reset() |> assign(:error, message)}
    end
  end

  def handle_event("created", _response, socket), do: {:noreply, socket}

  def handle_event("remove", %{"id" => id}, socket) do
    Login.remove_passkey(id, socket.assigns.login_id)
    {:noreply, load(socket)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section id={@id} class="card mt-5 max-w-[640px] px-5 py-4">
      <h3 class="text-lg font-semibold">Passkeys</h3>
      <p class="mt-1 text-soft">
        Open Homeyard with your fingerprint, face or screen lock in place of the password. Everyone
        who uses Homeyard can have their own. The password keeps working.
      </p>
      <ul :if={@passkeys != []} id="passkeys" class="mt-3 divide-y divide-ink/10">
        <li
          :for={passkey <- @passkeys}
          id={"passkey-#{passkey.id}"}
          class="flex min-h-[60px] items-center justify-between gap-4 py-2"
        >
          <span class="min-w-0">
            <span class="block font-medium [overflow-wrap:anywhere]">{passkey.name}</span>
            <span class="block text-sm text-soft">
              <%= cond do %>
                <% passkey.id == @used -> %>
                  Used by this browser
                <% passkey.used_at -> %>
                  Last used
                  <time
                    id={"passkey-time-#{passkey.id}"}
                    phx-hook="LocalTimeHook"
                    phx-update="ignore"
                    datetime={DateTime.to_iso8601(passkey.used_at)}
                  >
                    {Calendar.strftime(passkey.used_at, "%Y-%m-%d %H:%M UTC")}
                  </time>
                <% true -> %>
                  Not used yet
              <% end %>
            </span>
            <span :if={passkey.host != @host} class="block text-sm text-soft [overflow-wrap:anywhere]">
              Only works on {passkey.host}
            </span>
          </span>
          <.button
            type="button"
            variant="secondary"
            phx-click="remove"
            phx-value-id={passkey.id}
            phx-target={@myself}
            data-confirm={"Remove #{passkey.name}? This also logs out the other browsers that used it."}
            aria-label={"Remove #{passkey.name}"}
          >
            Remove
          </.button>
        </li>
      </ul>

      <p :if={!@origin} id="no-passkeys-here" class="mt-3">
        Browsers only allow passkeys with HTTPS. To add one, set up <.link
          patch={~p"/settings/https"}
          class="underline"
        >HTTPS</.link>, and open Homeyard on that address.
      </p>
      <.button
        :if={@origin && !@step}
        type="button"
        variant="secondary"
        class="mt-3"
        phx-click="start"
        phx-target={@myself}
      >
        Add a passkey
      </.button>

      <form
        :if={@step == :password}
        id="passkey-form"
        phx-submit="confirm"
        phx-target={@myself}
        class="mt-4 flex flex-col gap-4"
      >
        <div>
          <label for="passkey-name" class="mb-1 block font-medium">Name</label>
          <input
            type="text"
            id="passkey-name"
            name="name"
            value={@name}
            required
            maxlength="60"
            placeholder="Such as Phone of Anna"
            autocomplete="off"
            class="min-h-[44px] w-full rounded-xl border-ink/30 bg-field text-ink placeholder:text-soft"
          />
        </div>
        <div>
          <label for="passkey-password" class="mb-1 block font-medium">Password of Homeyard</label>
          <input
            type="password"
            id="passkey-password"
            name="password"
            required
            autocomplete="current-password"
            class="min-h-[44px] w-full rounded-xl border-ink/30 bg-field text-ink"
          />
        </div>
        <div class="flex flex-wrap gap-2">
          <.button type="submit">Continue</.button>
          <.button type="button" variant="secondary" phx-click="cancel" phx-target={@myself}>
            Cancel
          </.button>
        </div>
      </form>

      <div
        :if={@step == :create}
        id="passkey-create"
        phx-hook="PasskeyHook"
        data-options={Jason.encode!(@options)}
        class="mt-4"
      >
        <p>The next button lets your browser ask where to keep “{@name}”.</p>
        <p
          id="passkey-create-error"
          phx-update="ignore"
          role="alert"
          class="mt-2 text-warn empty:hidden"
        >
        </p>
        <div class="mt-3 flex flex-wrap gap-2">
          <.button type="button" data-create>Create the passkey</.button>
          <.button type="button" variant="secondary" phx-click="cancel" phx-target={@myself}>
            Cancel
          </.button>
        </div>
      </div>
      <p :if={@error} role="alert" class="mt-3 text-warn">{@error}</p>
    </section>
    """
  end
end
