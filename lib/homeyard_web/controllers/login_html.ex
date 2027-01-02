defmodule HomeyardWeb.LoginHTML do
  use HomeyardWeb, :html

  def show(assigns) do
    ~H"""
    <div class="wall flex min-h-screen flex-col items-center justify-center px-4 py-7 text-[15px] leading-[1.4]">
      <main class="panel flex w-full max-w-[420px] flex-col gap-5 px-6 py-8 sm:px-8">
        <HomeyardWeb.Logo.logo class="h-12 self-start" />
        <div>
          <h1 class="text-2xl font-semibold">{@page_title}</h1>
          <p :if={@set_up} class="mt-1 text-soft">
            Everyone who knows it controls this machine, so pick one that you don't use elsewhere.
          </p>
        </div>
        <.form for={%{}} action={~p"/login"} class="flex flex-col gap-4">
          <%!-- Password managers want a name to save the password with --%>
          <input type="text" name="username" value="admin" autocomplete="username" hidden />
          <div>
            <label for="password" class="mb-1 block font-medium">Password</label>
            <input
              type="password"
              id="password"
              name="password"
              required
              autofocus
              minlength={@set_up && "8"}
              autocomplete={if @set_up, do: "new-password", else: "current-password"}
              class={input_class()}
            />
          </div>
          <div :if={@set_up}>
            <label for="password-confirmation" class="mb-1 block font-medium">
              The same password again
            </label>
            <input
              type="password"
              id="password-confirmation"
              name="password_confirmation"
              required
              autocomplete="new-password"
              class={input_class()}
            />
          </div>
          <p :if={@error} role="alert" class="text-warn">{@error}</p>
          <.button type="submit">{if @set_up, do: "Save and log in", else: "Log in"}</.button>
        </.form>
        <%!-- Shown by assets/js/passkeys.ts when the browser has them --%>
        <.form :if={@passkey} for={%{}} id="passkey-login" action={~p"/login"} hidden>
          <input type="hidden" name="passkey" />
          <.button type="submit" variant="secondary" class="w-full">
            <.icon name="hero-finger-print" class="h-5 w-5" /> Use a passkey
          </.button>
          <p role="alert" class="mt-3 text-warn empty:hidden"></p>
        </.form>
      </main>
      <div :if={@set_up} class="mt-5"><HomeyardWeb.Layouts.about_links /></div>
    </div>
    """
  end

  defp input_class,
    do: "min-h-[44px] w-full rounded-xl border-ink/30 bg-field text-ink placeholder:text-soft"
end
