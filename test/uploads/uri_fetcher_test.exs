defmodule Entrepot.Uploads.URIFetcherTest do
  # Changes the app env
  use ExUnit.Case, async: false

  defmodule TestFetcher do
    @behaviour Entrepot.Fetcher

    @impl true
    def fetch(uri, opts) do
      send(Process.get(:fetcher_test_pid) || self(), {:fetched, uri, opts})
      {:ok, "from fetcher"}
    end
  end

  defmodule PairFetcher do
    def body(uri), do: {:ok, "from pair #{uri.host}"}
  end

  setup do
    # Restore the stub from test_helper
    on_exit(fn ->
      Application.put_env(:entrepot, :uri_fetcher, Entrepot.NetworkDisabledFetcher)
    end)
  end

  test "a fetcher module gets fetch/2 with the URI" do
    Application.put_env(:entrepot, :uri_fetcher, TestFetcher)
    uri = URI.parse("http://example.com/a.txt")

    assert {:ok, "from fetcher"} = Entrepot.Upload.contents(uri)
    assert_received {:fetched, ^uri, []}
  end

  test "a {module, function} pair still works" do
    Application.put_env(:entrepot, :uri_fetcher, {PairFetcher, :body})

    assert {:ok, "from pair example.com"} =
             Entrepot.Upload.contents(URI.parse("http://example.com/a.txt"))
  end

  describe "without config" do
    @describetag :bypass

    test "the default fetcher gets the body over :httpc" do
      Application.delete_env(:entrepot, :uri_fetcher)
      server = Bypass.open()

      Bypass.stub(server, "GET", "/file-path", fn conn -> Plug.Conn.resp(conn, 200, "hello") end)

      assert {:ok, "hello"} =
               Entrepot.Upload.contents(URI.parse("http://localhost:#{server.port}/file-path"))
    end
  end
end
