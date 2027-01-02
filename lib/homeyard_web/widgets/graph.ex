defmodule HomeyardWeb.Widgets.Graph do
  @moduledoc """
  A value with how it changed, for the widgets that measure something.
  """
  use HomeyardWeb, :html

  attr :title, :string, required: true
  attr :value, :string, required: true
  attr :history, :list, required: true
  attr :max, :any, required: true
  attr :class, :string, required: true, doc: "the text color, which the graph is drawn in"

  def graph(assigns) do
    ~H"""
    <section class="glass overflow-hidden">
      <div class="px-[22px] pt-5">
        <h2 class="text-[15px] font-medium text-label">{@title}</h2>
        <div class="mt-0.5 whitespace-nowrap text-[32px] font-medium leading-[1.4]">{@value}</div>
      </div>
      <.line history={@history} max={@max} class={@class} />
    </section>
    """
  end

  attr :history, :list, required: true
  attr :min, :any, default: 0
  attr :max, :any, required: true
  attr :class, :string, required: true

  def line(assigns) do
    assigns = assign(assigns, :path, points(assigns.history, assigns.min, assigns.max))

    ~H"""
    <svg
      aria-hidden="true"
      width="100%"
      height="58"
      viewBox="0 0 160 58"
      preserveAspectRatio="none"
      class={["block", @class]}
    >
      <g :if={@path}>
        <path d={"#{@path}V58H0z"} fill="currentColor" fill-opacity=".27" />
        <path
          d={@path}
          fill="none"
          stroke="currentColor"
          stroke-width="2.5"
          vector-effect="non-scaling-stroke"
        />
      </g>
    </svg>
    """
  end

  # A smooth line through the measurements, on a canvas of 160 by 58
  defp points([], _min, _max), do: nil
  defp points([value], min, max), do: points([value, value], min, max)

  defp points(history, min, max) do
    step = 160 / (length(history) - 1)

    [first | points] =
      Enum.map(history, &Float.round(54 - 48 * min((&1 - min) / (max - min), 1), 1))

    {path, _} =
      points
      |> Enum.with_index(1)
      |> Enum.map_reduce(first, fn {y, index}, previous ->
        x = Float.round(index * step, 1)
        middle = Float.round((index - 0.5) * step, 1)
        {"C#{middle} #{previous} #{middle} #{y} #{x} #{y}", y}
      end)

    "M0 #{first}#{path}"
  end
end
