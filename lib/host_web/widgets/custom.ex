defmodule HostWeb.Widgets.Custom do
  @moduledoc """
  A widget that is described by a file, see `Host.Widgets`.
  """
  use HostWeb, :html

  import HostWeb.ContainerLive.Components, only: [format_bytes: 1]

  attr :title, :string, required: true
  attr :shown, :map, default: nil
  attr :error, :string, default: nil

  def card(assigns) do
    ~H"""
    <section class="glass px-[22px] py-5">
      <h2 class="text-[15px] font-medium text-label [overflow-wrap:anywhere]">{@title}</h2>
      <div class={["mt-0.5 text-[32px] font-medium leading-[1.4]", @error && "opacity-60"]}>
        <span class="[overflow-wrap:anywhere]">{if @shown, do: format(@shown.value), else: "–"}</span>
      </div>
      <p :if={@shown && (@shown.label || @shown.detail)} class="text-sm [overflow-wrap:anywhere]">
        {[@shown.label, @shown.detail && format(@shown.detail)]
        |> Enum.reject(&is_nil/1)
        |> Enum.join(" · ")}
      </p>
      <p :if={@error} class="mt-1.5 text-sm text-warn [overflow-wrap:anywhere]">
        {if @shown, do: "Out of date. "}{@error}
      </p>
    </section>
    """
  end

  @doc """
  Writes a value from `Host.Widgets.Request`.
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
