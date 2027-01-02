defmodule Homeyard.Docker.Registry do
  @moduledoc """
  Asks a registry, such as Docker Hub, what it has of an image.

  This never downloads an image, and only asks for what anyone can see. Images of
  registries that need an account give an error.
  """

  @docker_hub "registry-1.docker.io"

  @manifests Enum.join(
               ~w(application/vnd.oci.image.index.v1+json
                  application/vnd.docker.distribution.manifest.list.v2+json
                  application/vnd.oci.image.manifest.v1+json
                  application/vnd.docker.distribution.manifest.v2+json),
               ", "
             )

  @max_redirects 3
  @max_pages 30

  @type ref :: %{host: String.t(), repo: String.t(), tag: String.t(), pinned: boolean()}
  @type error :: {:error, :rate_limited | :not_found | :unavailable}

  @doc """
  Reads the name of an image, like `postgres:18` or `ghcr.io/owner/app`.

  It is `pinned` when it says exactly which image it is, with a digest.
  """
  @spec parse(String.t()) :: {:ok, ref()} | :error
  def parse(image) do
    {name, pinned} =
      case String.split(image, "@", parts: 2) do
        [name, _digest] -> {name, true}
        [name] -> {name, false}
      end

    # A colon before the last slash is of a port
    with [_, name | tag] <- Regex.run(~r{\A([\w./:-]+?)(?::([\w][\w.-]*))?\z}, name) do
      {host, repo} = split_host(name)
      tag = List.first(tag) || "latest"

      if repo =~ ~r{\A[a-z0-9][a-z0-9._/-]*\z},
        do: {:ok, %{host: host, repo: repo, tag: tag, pinned: pinned}},
        else: :error
    else
      _ -> :error
    end
  end

  defp split_host(name) do
    case String.split(name, "/", parts: 2) do
      [host, repo] when host in ["docker.io", "index.docker.io"] ->
        {@docker_hub, official(repo)}

      [host, repo] ->
        if host == "localhost" or host =~ ~r/[.:]/,
          do: {host, repo},
          else: {@docker_hub, name}

      [repo] ->
        {@docker_hub, official(repo)}
    end
  end

  defp official(repo), do: if(repo =~ "/", do: repo, else: "library/" <> repo)

  @doc """
  The digest of what the tag of an image is now.
  """
  @spec digest(ref()) :: {:ok, String.t()} | error()
  def digest(ref) do
    url = "#{base(ref)}/manifests/#{ref.tag}"

    # Only asks for the headers, which Docker Hub doesn't count as a download:
    # https://docs.docker.com/docker-hub/usage/pulls/
    with {:ok, response, _token} <- request(:head, url, nil) do
      case header(response, "docker-content-digest") do
        nil -> {:error, :unavailable}
        digest -> {:ok, digest}
      end
    end
  end

  @doc """
  The tags of an image, among which a newer version than its own would be.

  Some have tens of thousands, for each change that was ever made. GitHub has them
  in the order they were made, so those before this one aren't needed.
  """
  @spec tags(ref()) :: {:ok, [String.t()]} | error() | {:error, :too_many}
  def tags(ref) do
    query = if ref.host == "ghcr.io", do: [n: 1000, last: ref.tag], else: [n: 1000]
    tags("#{base(ref)}/tags/list?#{URI.encode_query(query)}", nil, [], @max_pages)
  end

  # Without all of them, the newest one isn't known
  defp tags(_url, _token, _tags, 0), do: {:error, :too_many}

  defp tags(url, token, tags, pages) do
    with {:ok, response, token} <- request(:get, url, token),
         {:ok, %{"tags" => more}} when is_list(more) or is_nil(more) <-
           Jason.decode(response.body) do
      tags = tags ++ Enum.filter(more || [], &is_binary/1)

      case next(response, url) do
        nil -> {:ok, tags}
        next -> tags(next, token, tags, pages - 1)
      end
    else
      {:error, reason} when is_atom(reason) -> {:error, reason}
      _ -> {:error, :unavailable}
    end
  end

  defp next(response, url) do
    with link when is_binary(link) <- header(response, "link"),
         [_, next] <- Regex.run(~r/<([^>]+)>;\s*rel="?next"?/, link),
         next = URI.merge(url, next),
         true <- next.host == URI.parse(url).host do
      URI.to_string(next)
    else
      _ -> nil
    end
  end

  # Docker also only allows a registry without HTTPS on the machine itself
  defp base(%{host: host, repo: repo}) do
    scheme = if loopback?(URI.parse("//" <> host).host), do: "http", else: "https"
    "#{scheme}://#{host}/v2/#{repo}"
  end

  defp loopback?(host), do: host in ["localhost", "127.0.0.1"]

  # The registry says where to get a token, also for what is public
  defp request(method, url, token, redirects \\ @max_redirects) do
    headers =
      [{"accept", if(method == :head, do: @manifests, else: "application/json")}] ++
        if(token, do: [{"authorization", "Bearer " <> token}], else: [])

    case send_request(method, url, headers) do
      {:ok, %{status: 200} = response} ->
        {:ok, response, token}

      {:ok, %{status: 401} = response} when token == nil ->
        with {:ok, token} <- token(header(response, "www-authenticate")),
             do: request(method, url, token, redirects)

      {:ok, %{status: status} = response} when status in 301..308 and redirects > 0 ->
        # The token is only for this registry
        with location when is_binary(location) <- header(response, "location"),
             next = URI.merge(url, location),
             true <- allowed?(next) do
          token = if next.host == URI.parse(url).host, do: token
          request(method, URI.to_string(next), token, redirects - 1)
        else
          _ -> {:error, :unavailable}
        end

      {:ok, %{status: 429}} ->
        {:error, :rate_limited}

      {:ok, %{status: status}} when status in [401, 403, 404] ->
        {:error, :not_found}

      _ ->
        {:error, :unavailable}
    end
  end

  defp token("Bearer " <> params) do
    params =
      Map.new(Regex.scan(~r/(\w+)="([^"]*)"/, params), fn [_, key, text] -> {key, text} end)

    realm = URI.parse(params["realm"] || "")

    with true <- allowed?(realm),
         query = params |> Map.take(["service", "scope"]) |> URI.encode_query(),
         url = realm |> URI.append_query(query) |> URI.to_string(),
         {:ok, %{status: 200, body: body}} <- send_request(:get, url, []),
         {:ok, %{} = answer} <- Jason.decode(body),
         token when is_binary(token) <- answer["token"] || answer["access_token"] do
      {:ok, token}
    else
      {:ok, %{status: 429}} -> {:error, :rate_limited}
      {:ok, %{status: status}} when status in [401, 403, 404] -> {:error, :not_found}
      _ -> {:error, :unavailable}
    end
  end

  defp token(_other), do: {:error, :not_found}

  defp allowed?(%URI{scheme: "https", host: host}), do: host not in [nil, ""]
  defp allowed?(%URI{scheme: "http", host: host}), do: loopback?(host)
  defp allowed?(_uri), do: false

  defp send_request(method, url, headers) do
    # Not kept for the next time, as it can be dead by then
    method
    |> Finch.build(url, [{"connection", "close"}, {"user-agent", "Homeyard"} | headers])
    |> Finch.request(Homeyard.Finch, receive_timeout: 20_000)
  end

  defp header(response, name) do
    Enum.find_value(response.headers, fn {key, text} -> String.downcase(key) == name && text end)
  end
end
