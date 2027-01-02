defmodule HomeyardWeb.Widgets.Custom do
  @moduledoc """
  A widget that is described by a file, see `Homeyard.Widgets`.
  """
  use HomeyardWeb, :html

  import HomeyardWeb.ContainerLive.Components, only: [format_bytes: 1]

  alias HomeyardWeb.Widgets.Graph

  attr :title, :string, required: true
  attr :shown, :map, default: nil
  attr :error, :string, default: nil

  def card(assigns) do
    ~H"""
    <section class="glass overflow-hidden">
      <div class="px-[22px] py-5">
        <h2 class="text-[15px] font-medium text-label [overflow-wrap:anywhere]">{@title}</h2>
        <div class={@error && "opacity-60"}>
          <.list :if={@shown && @shown.type == :list} shown={@shown} />
          <div
            :if={!@shown || @shown.type != :list}
            class="mt-0.5 text-[32px] font-medium leading-[1.4] [overflow-wrap:anywhere]"
          >
            {if @shown, do: format(@shown.value), else: "–"}
          </div>
          <div
            :if={@shown && @shown.type == :progress}
            role="img"
            aria-label={"#{round(@shown.percent)}%"}
            class="my-3 h-3 overflow-hidden rounded-md bg-ink/20"
          >
            <div class="h-full bg-graph-2" style={"width: #{@shown.percent}%"} />
          </div>
          <p :if={text = below(@shown)} class="text-sm [overflow-wrap:anywhere]">{text}</p>
        </div>
        <p :if={@error} class="mt-1.5 text-sm text-warn [overflow-wrap:anywhere]">
          {if @shown, do: "Out of date. "}{@error}
        </p>
      </div>
      <.history :if={@shown && @shown.type == :graph} shown={@shown} />
    </section>
    """
  end

  attr :shown, :map, required: true

  defp list(assigns) do
    ~H"""
    <p :if={@shown.items == []} class="mt-1.5">{@shown.empty}</p>
    <ul :if={@shown.items != []} class="mt-1.5 divide-y divide-ink/10">
      <li :for={item <- @shown.items} class="flex items-baseline justify-between gap-4 py-1.5">
        <span class="min-w-0 truncate" title={format(item.value)}>{format(item.value)}</span>
        <span :if={item.detail} class="flex-none text-sm tabular-nums text-soft">
          {format(item.detail)}
        </span>
      </li>
    </ul>
    """
  end

  attr :shown, :map, required: true

  defp history(assigns) do
    history = points(assigns.shown)
    {lowest, highest} = Enum.min_max(history)
    min = if assigns.shown.from == :zero, do: min(lowest, 0), else: lowest

    # Leaves some space above, and a line without changes in the lower part
    room = if highest > min, do: (highest - min) * 1.2, else: 1
    assigns = assign(assigns, history: history, min: min, max: min + room)

    ~H"""
    <Graph.line history={@history} min={@min} max={@max} class="text-graph-1" />
    """
  end

  # Before there is any history, such as in the preview
  defp points(%{history: history, number: number}),
    do: if(history in [nil, []], do: [number], else: history)

  defp below(nil), do: nil

  defp below(shown) do
    texts = [
      shown.label,
      shown[:detail] && format(shown.detail),
      shown[:max] && format(shown.max),
      shown.type == :graph && range(shown)
    ]

    case Enum.filter(texts, & &1) do
      [] -> nil
      texts -> Enum.join(texts, " · ")
    end
  end

  # The graph has no numbers of its own
  defp range(shown) do
    case Enum.min_max(points(shown)) do
      {same, same} ->
        nil

      {low, high} ->
        "#{format(%{shown.value | raw: low})} to #{format(%{shown.value | raw: high})}"
    end
  end

  @doc """
  Writes a value from `Homeyard.Widgets.Request`.
  """
  def format(value), do: value.before <> text(value) <> value.after

  defp text(%{raw: bytes, format: :bytes}) when is_number(bytes), do: format_bytes(bytes)
  defp text(%{raw: number} = value) when is_number(number), do: number(number, value.decimals)
  defp text(%{raw: true}), do: "Yes"
  defp text(%{raw: false}), do: "No"
  defp text(%{raw: text}), do: text

  defp number(number, nil) when is_integer(number), do: thousands(number)
  defp number(number, nil), do: number(number, 1)
  defp number(number, 0), do: number |> round() |> thousands()

  defp number(number, decimals) do
    [whole, rest] =
      (number / 1) |> :erlang.float_to_binary(decimals: decimals) |> String.split(".")

    sign = if String.starts_with?(whole, "-"), do: "-", else: ""
    sign <> (whole |> String.to_integer() |> abs() |> thousands()) <> "." <> rest
  end

  defp thousands(number),
    do: number |> Integer.to_string() |> String.replace(~r/(?<=\d)(?=(\d{3})+\z)/, ",")
end
