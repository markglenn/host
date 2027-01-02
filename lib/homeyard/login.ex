defmodule Homeyard.Login do
  @moduledoc """
  The password of Homeyard, and the browsers that are logged in with it or with a passkey.

  A login is in the database, so it survives a restart of Homeyard. The browser has a
  random token, and the database only the hash of it, which is the id of the login.
  """
  use Ecto.Schema

  import Ecto.Query

  alias Homeyard.Login.Attempts
  alias Homeyard.Login.Passkey
  alias Homeyard.Repo
  alias Homeyard.Settings

  @setting "password"
  @min_length 8
  # Without a visit for this long, a browser has to log in again
  @days 90
  @iterations 600_000

  @primary_key {:id, :string, autogenerate: false}
  schema "logins" do
    field :used_at, :utc_datetime
    # Of the passkey that it was made with, if it was
    field :passkey_id, :string
  end

  @spec password?() :: boolean()
  def password?, do: Settings.get(@setting) != nil

  @doc """
  Sets the first password, and logs in. Only works while there is none.
  """
  @spec set_up(String.t(), String.t()) :: {:ok, String.t()} | {:error, String.t()}
  def set_up(password, confirmation) do
    with :ok <- check_new(password, confirmation) do
      row = %{key: @setting, value: hash(password)}

      # Two visitors can do this at the same time, and only one may succeed
      case Repo.insert_all(Settings, [row], on_conflict: :nothing, log: false) do
        {1, _} -> {:ok, create()}
        {0, _} -> {:error, "Homeyard already has a password"}
      end
    end
  end

  @doc """
  Gives the token for a new login. The visitor is who to count wrong passwords for.
  """
  @spec log_in(String.t(), term()) :: {:ok, String.t()} | {:error, String.t()}
  def log_in(password, visitor) do
    with :ok <- check(password, visitor), do: {:ok, create()}
  end

  @doc """
  Gives the token for a new login with a passkey, from the answer of the browser to
  `Homeyard.Login.Passkey.request/1`.
  """
  @spec log_in_with_passkey(map(), term()) :: {:ok, String.t()} | {:error, String.t()}
  def log_in_with_passkey(response, key) do
    with {:ok, id} <- Passkey.verify(response, key), do: {:ok, create(id)}
  end

  @doc """
  Removes a passkey, and logs out the browsers that used it, but not the one with this
  login.
  """
  @spec remove_passkey(String.t(), String.t()) :: :ok
  def remove_passkey(id, login_id) do
    Repo.delete_all(where(Passkey, id: ^id))
    delete(where(__MODULE__, [login], login.passkey_id == ^id and login.id != ^login_id))
  end

  @doc """
  The passkey that the browser with this login used, if it did.
  """
  @spec passkey_id(String.t()) :: String.t() | nil
  def passkey_id(id), do: Repo.one(from l in __MODULE__, where: l.id == ^id, select: l.passkey_id)

  @doc """
  Asks a browser with this login for the password again.
  """
  @spec confirm(String.t(), String.t()) :: :ok | {:error, String.t()}
  def confirm(id, password), do: check(password, id)

  @doc """
  Changes the password, and logs out every browser but the one with this login.
  """
  @spec change_password(String.t(), String.t(), String.t(), String.t()) ::
          :ok | {:error, String.t()}
  def change_password(id, current, password, confirmation) do
    with :ok <- check_new(password, confirmation),
         :ok <- check(current, id) do
      Settings.put(@setting, hash(password), log: false)
      delete(where(__MODULE__, [login], login.id != ^id))
    end
  end

  @doc """
  The id of the login with this token, which counts as a visit.
  """
  @spec visit(term()) :: String.t() | nil
  def visit(token) when is_binary(token) do
    id = id(token)
    now = now()

    case Repo.one(where(active(), id: ^id)) do
      nil ->
        nil

      login ->
        # Precise enough, and saves writing for every page
        if DateTime.diff(now, login.used_at, :hour) >= 1,
          do: Repo.update_all(where(__MODULE__, id: ^id), set: [used_at: now])

        id
    end
  end

  def visit(_token), do: nil

  @spec active?(term()) :: boolean()
  def active?(id) when is_binary(id), do: Repo.exists?(where(active(), id: ^id))
  def active?(_id), do: false

  @spec log_out(String.t()) :: :ok
  def log_out(id), do: delete(where(__MODULE__, id: ^id))

  @spec log_out_everywhere() :: :ok
  def log_out_everywhere, do: delete(__MODULE__)

  @doc """
  The topic that closes the connections of a login when it ends.
  """
  @spec topic(String.t()) :: String.t()
  def topic(id), do: "login:" <> id

  @doc """
  Removes the password and passkeys when there is a file `reset-password` next to the database, for
  who forgot it. Runs when Homeyard starts, before it can be opened.
  """
  @spec reset_on_request(Path.t()) :: :ignore
  def reset_on_request(path \\ reset_path()) do
    # When the file stays, this would happen again at every start
    case File.rm(path) do
      :ok ->
        Repo.delete_all(where(Settings, key: @setting))
        Repo.delete_all(__MODULE__)
        Repo.delete_all(Passkey)
        IO.puts("The password of Homeyard was removed. Open Homeyard to choose a new one.")

      {:error, :enoent} ->
        :ok

      {:error, reason} ->
        IO.puts(
          :stderr,
          "The password stays, as #{path} can't be deleted: #{:file.format_error(reason)}"
        )
    end

    :ignore
  end

  defp reset_path,
    do:
      Repo.config() |> Keyword.fetch!(:database) |> Path.dirname() |> Path.join("reset-password")

  def child_spec(_opts), do: %{id: __MODULE__, start: {__MODULE__, :reset_on_request, []}}

  defp create(passkey_id \\ nil) do
    token = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    Repo.delete_all(where(__MODULE__, [login], login.used_at <= ^oldest()))
    Repo.insert!(%__MODULE__{id: id(token), used_at: now(), passkey_id: passkey_id})
    token
  end

  defp delete(query) do
    ids = Repo.all(select(query, [login], login.id))
    Repo.delete_all(where(__MODULE__, [login], login.id in ^ids))
    for id <- ids, do: HomeyardWeb.Endpoint.broadcast(topic(id), "disconnect", %{})
    :ok
  end

  defp active, do: where(__MODULE__, [login], login.used_at > ^oldest())
  defp oldest, do: DateTime.add(now(), -@days, :day)
  defp now, do: DateTime.utc_now(:second)
  defp id(token), do: Base.url_encode64(:crypto.hash(:sha256, token), padding: false)

  defp check_new(password, confirmation) do
    cond do
      String.length(password) < @min_length ->
        {:error, "Use at least #{@min_length} characters"}

      password != confirmation ->
        {:error, "The passwords aren't the same"}

      true ->
        :ok
    end
  end

  # Counted before the password is checked, so many at the same time don't get around it
  defp check(password, visitor) do
    with :ok <- Attempts.add(visitor) do
      if correct?(password, Settings.get(@setting)) do
        Attempts.clear(visitor)
      else
        {:error, "That password isn't right"}
      end
    end
  end

  defp hash(password) do
    salt = :crypto.strong_rand_bytes(16)
    iterations = Application.get_env(:homeyard, __MODULE__, [])[:iterations] || @iterations
    hash = derive(password, salt, iterations)
    Enum.join(["pbkdf2-sha256", iterations, Base.encode64(salt), Base.encode64(hash)], "$")
  end

  defp correct?(_password, nil), do: false

  defp correct?(password, saved) do
    ["pbkdf2-sha256", iterations, salt, hash] = String.split(saved, "$")
    derived = derive(password, Base.decode64!(salt), String.to_integer(iterations))
    Plug.Crypto.secure_compare(derived, Base.decode64!(hash))
  end

  defp derive(password, salt, iterations),
    do: :crypto.pbkdf2_hmac(:sha256, password, salt, iterations, 32)
end
