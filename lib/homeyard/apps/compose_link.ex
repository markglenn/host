defmodule Homeyard.Apps.ComposeLink do
  @moduledoc """
  Downloads a Compose file from a link, to check it like one that is pasted.

  People copy the address of the page that shows a file, so for well-known sites
  that is replaced by the address of the file itself. A link to a repository on
  GitHub also works, when the file is where it usually is.
  """

  @max_size 200_000
  @max_redirects 4

  @names ~w(compose.yaml compose.yml docker-compose.yaml docker-compose.yml)

  @type file :: %{url: String.t(), name: String.t(), text: String.t()}

  @doc """
  Gets the file, with a name for the app that is made from the link.
  """
  @spec fetch(String.t()) :: {:ok, file()} | {:error, String.t()}
  def fetch(link) do
    with {:ok, uri} <- parse(link),
         urls = urls(uri),
         {:ok, url, text} <- first(urls) do
      {:ok, %{url: url, name: name(uri), text: text}}
    end
  end

  defp parse(link) do
    link = String.trim(link)
    link = if link =~ ~r{\A[a-z][a-z0-9+.-]*://}i, do: link, else: "https://" <> link

    case URI.new(link) do
      {:ok, %URI{scheme: scheme, host: host} = uri}
      when scheme in ["http", "https"] and host not in [nil, ""] ->
        {:ok, %{uri | fragment: nil, path: uri.path || "/"}}

      _ ->
        {:error, "This isn't a link to a file. It starts with https://"}
    end
  end

  @doc """
  Where the file of a link can be, in the order to try.
  """
  @spec urls(URI.t()) :: [String.t()]
  def urls(%URI{host: host} = uri) when host in ["github.com", "www.github.com"] do
    raw = "https://raw.githubusercontent.com/"

    case String.split(uri.path, "/", trim: true) do
      [owner, repo, kind, ref | [_ | _] = path] when kind in ["blob", "raw"] ->
        [raw <> Enum.join([owner, repo, ref | path], "/")]

      [owner, repo, "tree", ref | folder] ->
        for name <- @names, do: raw <> Enum.join([owner, repo, ref | folder] ++ [name], "/")

      [owner, repo] ->
        repo = String.replace_suffix(repo, ".git", "")
        for name <- @names, do: raw <> Enum.join([owner, repo, "HEAD", name], "/")

      _ ->
        [URI.to_string(uri)]
    end
  end

  def urls(%URI{host: "gist.github.com"} = uri) do
    case String.split(uri.path, "/", trim: true) do
      [owner, id] -> ["https://gist.github.com/#{owner}/#{id}/raw"]
      _ -> [URI.to_string(uri)]
    end
  end

  # GitLab, and Gitea or Forgejo such as on Codeberg, which are often self-hosted
  def urls(uri) do
    path =
      uri.path
      |> String.replace("/-/blob/", "/-/raw/", global: false)
      |> String.replace(~r{\A(/[^/]+/[^/]+)/src/(branch|tag|commit)/}, "\\1/raw/\\2/")

    [URI.to_string(%{uri | path: path})]
  end

  # The repository, or else the folder or the site that it is in
  defp name(%URI{host: host, path: path}) do
    parts = String.split(path, "/", trim: true)

    name =
      case {host, parts} do
        {"raw.githubusercontent.com", [_owner, repo | _]} -> repo
        {"gist.github.com", _} -> ""
        {_, [_owner, repo | _]} when host in ["github.com", "www.github.com"] -> repo
        {_, [_owner, repo, kind | _]} when kind in ~w(blob raw tree src -) -> repo
        {_, [_, _ | _]} -> Enum.at(parts, -2)
        _ -> host |> String.replace_prefix("www.", "") |> String.split(".") |> hd()
      end

    name
    |> String.replace_suffix(".git", "")
    |> URI.decode()
    |> String.split(~r/[^\p{L}\p{N}]+/u, trim: true)
    |> Enum.map_join(" ", fn <<first::utf8, rest::binary>> ->
      String.upcase(<<first::utf8>>) <> rest
    end)
    |> String.slice(0, 60)
  end

  defp first([url | others]) do
    case download(url, @max_redirects) do
      {:ok, text} -> {:ok, url, text}
      {:error, :not_found} when others != [] -> first(others)
      {:error, :not_found} -> {:error, not_found(url)}
      {:error, message} -> {:error, message}
    end
  end

  defp not_found("https://raw.githubusercontent.com/" <> _),
    do:
      "There is no Compose file at that link. Open the file on GitHub, and copy the link of that page"

  defp not_found(_url), do: "There is nothing at that link, or it needs an account"

  defp download(url, redirects) do
    # Not kept for the next time, as it can be dead by then
    request = Finch.build(:get, url, [{"connection", "close"}, {"user-agent", "Homeyard"}])
    start = %{status: nil, headers: [], body: [], size: 0}

    case Finch.stream_while(request, Homeyard.Finch, start, &receive_part/2,
           receive_timeout: 15_000
         ) do
      {:ok, %{size: size}} when size > @max_size ->
        {:error, "That file is too large for a Compose file"}

      {:ok, %{status: 200} = answer} ->
        read(answer)

      {:ok, %{status: status} = answer} when status in [301, 302, 303, 307, 308] ->
        redirect(url, header(answer, "location"), redirects)

      {:ok, %{status: status}} when status in [401, 403, 404, 410] ->
        {:error, :not_found}

      {:ok, %{status: status}} ->
        {:error,
         "#{URI.parse(url).host} can't give the file now (error #{status}). Try it again later"}

      {:error, _reason, _answer} ->
        {:error, "Homeyard can't reach #{URI.parse(url).host}"}
    end
  end

  defp redirect(_url, nil, _redirects), do: {:error, :not_found}
  defp redirect(_url, _location, 0), do: {:error, "That link keeps leading to other ones"}

  defp redirect(url, location, redirects) do
    from = URI.parse(url)

    case URI.new(location) do
      {:ok, to} ->
        to = URI.merge(from, to)

        if to.scheme == "https" or (to.scheme == "http" and from.scheme == "http"),
          do: download(URI.to_string(%{to | fragment: nil}), redirects - 1),
          else: {:error, "That link leads to an address that isn't secure"}

      {:error, _part} ->
        {:error, :not_found}
    end
  end

  defp read(answer) do
    text =
      answer.body
      |> Enum.reverse()
      |> IO.iodata_to_binary()
      |> String.replace_prefix("\uFEFF", "")

    cond do
      to_string(header(answer, "content-type")) =~ "text/html" or
          text =~ ~r/\A\s*<(!doctype|html)/i ->
        {:error,
         "That link is for a web page. Use the link of the file itself, which is often called Raw"}

      not String.valid?(text) or String.contains?(text, <<0>>) ->
        {:error, "That link isn't for a text file"}

      String.trim(text) == "" ->
        {:error, "That file is empty"}

      true ->
        {:ok, text}
    end
  end

  defp receive_part({:status, status}, answer), do: {:cont, %{answer | status: status}}
  defp receive_part({:headers, headers}, answer), do: {:cont, %{answer | headers: headers}}
  defp receive_part({:trailers, _headers}, answer), do: {:cont, answer}

  defp receive_part({:data, data}, answer) do
    answer = %{answer | body: [data | answer.body], size: answer.size + byte_size(data)}
    {if(answer.size > @max_size, do: :halt, else: :cont), answer}
  end

  defp header(answer, name),
    do:
      Enum.find_value(answer.headers, fn {key, text} -> String.downcase(key) == name && text end)
end
