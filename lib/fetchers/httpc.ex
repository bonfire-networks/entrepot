defmodule Entrepot.Fetchers.Httpc do
  @moduledoc """
  The default `Entrepot.Fetcher`. It fetches the URI with `:httpc`, which does not restrict the target host, the redirects or the size of the body. It gives up after 15 seconds.

  Set another fetcher with `config :entrepot, :uri_fetcher, MyApp.MyFetcher` if the URIs come from users.
  """

  @behaviour Entrepot.Fetcher

  @impl true
  def fetch(%URI{} = uri, _opts \\ []) do
    download =
      Task.async(fn ->
        :httpc.request(:get, {uri |> URI.to_string() |> String.to_charlist(), []}, [],
          body_format: :binary
        )
      end)

    case download |> Task.await(15_000) do
      {:ok, {{~c"HTTP/1.1", 200, ~c"OK"}, _headers, body}} ->
        {:ok, body}

      {:ok, {{~c"HTTP/1.1", code, _}, _headers, _}} ->
        {:error, "Unsuccessful response code: #{code}"}

      {:error, {reason, _}} ->
        {:error, reason}
    end
  end
end
