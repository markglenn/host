defmodule HomeyardWeb.Widgets.Clock do
  @moduledoc false
  use HomeyardWeb.Widget

  @impl true
  def name, do: "Clock"

  @impl true
  def size, do: :wide

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :now, NaiveDateTime.local_now())

    ~H"""
    <div id="clock" phx-hook="ClockHook" phx-update="ignore" data-format={@clock}>
      <h1 data-clock="greeting" class="text-[26px] font-medium leading-[1.4]">Welcome</h1>
      <div
        data-clock="time"
        class="text-[80px] font-light leading-[1.05] tracking-[-0.03em] tabular-nums sm:text-[104px]"
      >
        {Calendar.strftime(@now, if(@clock == "24", do: "%H:%M", else: "%-I:%M"))}
      </div>
      <div data-clock="date" class="mt-1 text-lg text-label">
        {Calendar.strftime(@now, "%A, %B %-d")}
      </div>
    </div>
    """
  end
end
