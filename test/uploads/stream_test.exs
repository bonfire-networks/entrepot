defmodule Entrepot.Uploads.StreamTest do
  # Changes the app env
  use ExUnit.Case, async: false

  alias Entrepot.{Locator, Upload}

  defmodule StreamFetcher do
    @behaviour Entrepot.Fetcher

    @impl true
    def fetch(_uri, _opts) do
      send(Process.get(:fetcher_test_pid) || self(), :fetch_called)
      {:ok, "whole body"}
    end

    @impl true
    def fetch_stream(uri, opts) do
      send(Process.get(:fetcher_test_pid) || self(), {:fetch_stream_called, uri, opts})
      {:ok, Stream.map(["a", "b", "c"], & &1)}
    end
  end

  defmodule RefusingFetcher do
    @behaviour Entrepot.Fetcher

    @impl true
    def fetch(_uri, _opts) do
      send(Process.get(:fetcher_test_pid) || self(), :fetch_called)
      {:ok, "whole body"}
    end

    @impl true
    def fetch_stream(_uri, _opts), do: {:error, :boom}
  end

  defmodule FetchOnlyFetcher do
    @behaviour Entrepot.Fetcher

    @impl true
    def fetch(_uri, _opts) do
      send(Process.get(:fetcher_test_pid) || self(), :fetch_called)
      {:ok, "whole body"}
    end
  end

  defmodule PairFetcher do
    def body(_uri) do
      send(Process.get(:fetcher_test_pid) || self(), :fetch_called)
      {:ok, "from pair"}
    end
  end

  setup do
    on_exit(fn ->
      Application.put_env(:entrepot, :uri_fetcher, Entrepot.NetworkDisabledFetcher)
    end)
  end

  describe "stream/2 of a stream" do
    test "a Stream gives the same bytes as contents/1" do
      stream = Stream.map(["a", "b"], & &1)

      assert {:ok, got} = Upload.stream(stream, [])
      assert Enum.join(got) == "ab"
      assert Enum.join(Upload.contents(stream)) == "ab"
    end

    test "a File.Stream gives the same bytes as contents/1" do
      path = Path.join(System.tmp_dir!(), "entrepot_stream_test_#{System.unique_integer([:positive])}")
      File.write!(path, "file bytes")
      on_exit(fn -> File.rm(path) end)

      stream = File.stream!(path, 4)

      assert {:ok, got} = Upload.stream(stream, [])
      assert Enum.join(got) == "file bytes"
      assert Enum.join(Upload.contents(stream)) == "file bytes"
    end
  end

  describe "stream/2 of uploads that have a path" do
    test "a Plug.Upload gives nil" do
      assert nil == Upload.stream(%Plug.Upload{path: "/nowhere", filename: "x"}, [])
    end

    test "the mocks give nil" do
      assert nil == Upload.stream(%Entrepot.MockUpload{}, [])
      assert nil == Upload.stream(%Entrepot.UnreadableUpload{}, [])
    end
  end

  describe "stream/2 of a Locator" do
    test "on Disk gives the stored file" do
      name = "stream_test_#{System.unique_integer([:positive])}"
      File.mkdir_p!("tmp")
      File.write!("tmp/#{name}", "stored bytes")
      on_exit(fn -> File.rm("tmp/#{name}") end)

      locator = %Locator{id: name, storage: Entrepot.Storages.Disk}

      assert {:ok, got} = Upload.stream(locator, [])
      assert Enum.join(got) == "stored bytes"
    end

    test "on Disk, a missing file gives an error" do
      locator = %Locator{id: "stream_test_missing", storage: Entrepot.Storages.Disk}

      assert {:error, _} = Upload.stream(locator, [])
    end
  end

  describe "stream/2 of a URI" do
    setup do
      Process.put(:fetcher_test_pid, self())
      %{uri: URI.parse("http://example.com/a.png")}
    end

    test "a fetcher with fetch_stream/2 gives the stream, with opts[:fetch_opts]", %{uri: uri} do
      Application.put_env(:entrepot, :uri_fetcher, StreamFetcher)

      assert {:ok, got} = Upload.stream(uri, fetch_opts: [x: 1])
      assert Enum.join(got) == "abc"
      assert_received {:fetch_stream_called, ^uri, [x: 1]}
      refute_received :fetch_called
    end

    test "a fetcher without fetch_stream/2 gives nil and fetch/2 is not called", %{uri: uri} do
      Application.put_env(:entrepot, :uri_fetcher, FetchOnlyFetcher)

      assert nil == Upload.stream(uri, [])
      refute_received :fetch_called
    end

    test "a {module, function} pair gives nil and is not called", %{uri: uri} do
      Application.put_env(:entrepot, :uri_fetcher, {PairFetcher, :body})

      assert nil == Upload.stream(uri, [])
      refute_received :fetch_called
    end

    test "a refusal from fetch_stream/2 comes back and fetch/2 is not called", %{uri: uri} do
      Application.put_env(:entrepot, :uri_fetcher, RefusingFetcher)

      assert {:error, :boom} = Upload.stream(uri, [])
      refute_received :fetch_called
    end
  end
end
