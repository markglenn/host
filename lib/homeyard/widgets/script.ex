defmodule Homeyard.Widgets.Script do
  @moduledoc """
  Runs the Lua script of a widget, for services that need more than one request.

  A script gets the `settings`, and `http` to make requests with. It has no files,
  commands or other code. It returns the data, as if that was the response.

  `run/3` must be called in a process of its own that has `limit/0`, as a script
  can use up the memory.
  """

  require Logger

  @name "script.lua"
  @max_size 100_000
  @max_requests 10
  @max_instructions 10_000_000
  @max_depth 200
  @max_heap div(128 * 1024 * 1024, 8)

  # Those that say where a request goes, or where it ends
  @forbidden_headers ~w(host content-length transfer-encoding connection upgrade)

  @type request ::
          (:get | :post | :delete, String.t(), [{String.t(), String.t()}], binary() | nil ->
             {:ok, %{status: integer(), headers: map(), body: binary()}} | {:error, String.t()})

  @doc """
  Whether the script can be read. Doesn't run it.
  """
  @spec validate(String.t()) :: :ok | {:error, String.t()}
  def validate(code) when byte_size(code) > @max_size, do: {:error, "#{@name} is too large"}

  def validate(code) do
    case Lua.parse_chunk(code) do
      {:ok, _chunk} -> :ok
      {:error, error} -> {:error, syntax_error(error)}
    end
  end

  defp syntax_error(%{diagnostics: [%{message: message, position: %{line: line}} | _]}),
    do: "#{@name}:#{line}: #{String.trim(message)}"

  defp syntax_error(error), do: "#{@name}: #{Exception.message(error)}"

  @doc """
  Limits the memory of this process, which is killed when it uses more.
  """
  def limit do
    Process.flag(:max_heap_size, %{
      size: @max_heap,
      kill: true,
      error_logger: false,
      include_shared_binaries: true
    })

    Process.flag(:priority, :low)
  end

  @spec run(String.t(), map(), request()) :: {:ok, any()} | {:error, String.t()}
  def run(code, settings, request) do
    Process.put(__MODULE__, 0)

    lua =
      [max_instructions: @max_instructions, max_call_depth: @max_depth]
      |> Lua.new()
      |> Lua.set!([:settings], settings)
      |> Lua.set!([:print], &print/1)
      |> Lua.set!([:http, :encode], &encode/1)

    lua =
      for method <- [:get, :post, :delete], reduce: lua do
        lua -> Lua.set!(lua, [:http, method], &http(method, &1, &2, request))
      end

    {results, _lua} = Lua.eval!(lua, code, source: @name)
    {:ok, results |> List.first() |> data([])}
  rescue
    error in Lua.RuntimeException -> {:error, message(error)}
    error in Lua.CompilerException -> {:error, syntax_error(error)}
  catch
    {__MODULE__, message} -> {:error, message}
  end

  # What the script says with error() is meant for the user, other errors aren't
  defp message(%{kind: :error, value: value}) when is_binary(value) do
    value
    |> String.replace(~r/\A#{Regex.escape(@name)}:\d+: /, "")
    |> String.replace_invalid()
    |> String.slice(0, 200)
  end

  defp message(error) do
    text =
      if is_binary(error.value),
        do: error.value,
        else: error |> Exception.message() |> String.replace_prefix("Lua runtime error: ", "")

    place = if error.line, do: "#{@name}:#{error.line}", else: @name
    "#{place}: #{text}" |> String.replace_invalid() |> String.slice(0, 300)
  end

  defp print(values) do
    Logger.debug(fn -> "A widget prints: " <> Enum.map_join(values, " ", &inspect/1) end)
    []
  end

  defp encode([text | _]) when is_binary(text) or is_number(text),
    do: [URI.encode(to_string(text), &URI.char_unreserved?/1)]

  defp encode(_args), do: stop("http.encode needs a text")

  defp http(method, args, lua, request) do
    count = Process.get(__MODULE__) + 1
    Process.put(__MODULE__, count)
    if count > @max_requests, do: stop("The script makes more than #{@max_requests} requests")

    path = List.first(args)

    if not (is_binary(path) and String.valid?(path) and path =~ ~r/\A\/[^\s#[:cntrl:]]*\z/),
      do: stop("http.#{method} needs a path that starts with /, such as \"/api\"")

    options = args |> Enum.at(1) |> options(lua)
    json = if is_map_key(options, "json"), do: json(options["json"])
    type = if json, do: [{"content-type", "application/json"}], else: []

    case request.(method, path, type ++ headers(options["headers"]), json) do
      {:ok, response} ->
        {table, lua} =
          Lua.encode!(lua, %{
            "status" => response.status,
            "headers" => response.headers,
            "body" => response.body,
            "json" => decode(response.body)
          })

        {[table], lua}

      {:error, message} ->
        stop(message)
    end
  end

  defp options(nil, _lua), do: %{}

  defp options(table, lua) do
    case lua |> Lua.decode!(table) |> data(%{}) do
      options when is_map(options) -> options
      _ -> stop("The options of a request must be a table, such as {headers = {}}")
    end
  end

  defp headers(nil), do: []

  defp headers(headers) when is_map(headers) do
    for {name, value} <- headers do
      value = if is_number(value), do: to_string(value), else: value

      if name =~ ~r/\A[A-Za-z0-9-]+\z/ and String.downcase(name) not in @forbidden_headers and
           is_binary(value) and not (value =~ ~r/[[:cntrl:]]/),
         do: {String.downcase(name), value},
         else: stop("The script can't use the header #{inspect(name)}")
    end
  end

  defp headers(_headers), do: stop("The headers of a request must be a table")

  defp json(data) do
    case Jason.encode(data) do
      {:ok, json} -> json
      {:error, _} -> stop("The script sends something that can't be JSON")
    end
  end

  defp decode(body) do
    case Jason.decode(body) do
      {:ok, data} -> data
      {:error, _} -> nil
    end
  end

  # A table is a list of its keys and values, and doesn't tell what an empty one is.
  # Anything that isn't data, such as a function, becomes nil.
  defp data([], empty), do: empty

  defp data([{_, _} | _] = table, empty) do
    keys = Enum.map(table, &elem(&1, 0))

    if Enum.sort(keys) == Enum.to_list(1..length(keys)),
      do: table |> List.keysort(0) |> Enum.map(fn {_, value} -> data(value, empty) end),
      else:
        for(
          {key, value} <- table,
          is_number(key) or (is_binary(key) and String.valid?(key)),
          into: %{},
          do: {to_string(key), data(value, empty)}
        )
  end

  defp data(value, _empty) when is_number(value) or is_boolean(value), do: value
  defp data(value, _empty) when is_binary(value), do: if(String.valid?(value), do: value)
  defp data(_value, _empty), do: nil

  @spec stop(String.t()) :: no_return()
  defp stop(message), do: throw({__MODULE__, message})
end
