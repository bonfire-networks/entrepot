defmodule Entrepot.UploaderTest do
  use ExUnit.Case

  alias Entrepot.{Locator, Uploader}

  defmodule BasicUploader do
    use Uploader, storages: [temp: Entrepot.Storages.Mock, perm: Entrepot.Storages.Mock]
  end

  defmodule DynamicUploader do
    use Uploader, storages: {__MODULE__, :get_storages, []}

    def get_storages(_), do: [temp: Entrepot.Storages.Mock]
  end

  describe "store/2 with basic uploader and valid storage key" do
    setup do
      %{result: BasicUploader.store(%Locator{id: "fake"}, :temp)}
    end

    test "succeeds", %{result: result} do
      assert {:ok, _} = result
    end

    test "returns locator", %{result: result} do
      assert {_, %Locator{}} = result
    end
  end

  describe "store/2 with basic uploader invalid storage key" do
    test "raises" do
      assert_raise(RuntimeError, fn ->
        BasicUploader.store(%Locator{id: "fake"}, :wrong)
      end)
    end
  end

  describe "store/2 with dynamic uploader and valid storage key" do
    setup do
      %{result: BasicUploader.store(%Locator{id: "fake"}, :temp)}
    end

    test "succeeds", %{result: result} do
      assert {:ok, _} = result
    end
  end

  describe "store/3 of a URI" do
    defmodule DiskUploader do
      use Uploader, storages: [store: Entrepot.Storages.Disk]
    end

    defmodule StreamingFetcher do
      @behaviour Entrepot.Fetcher

      @impl true
      def fetch(_uri, _opts) do
        send(Process.get(:fetcher_test_pid) || self(), :fetch_called)
        {:ok, "whole body"}
      end

      @impl true
      def fetch_stream(uri, opts) do
        send(Process.get(:fetcher_test_pid) || self(), {:fetch_stream_called, uri, opts})
        {:ok, Stream.resource(fn -> ["str", "eam", "ed"] end, fn
          [] -> {:halt, []}
          [h | t] -> {[h], t}
        end, fn _ -> :ok end)}
      end
    end

    defmodule WholeBodyFetcher do
      @behaviour Entrepot.Fetcher

      @impl true
      def fetch(_uri, _opts), do: {:ok, "whole body"}
    end

    setup do
      Process.put(:fetcher_test_pid, self())
      Application.put_env(:entrepot, :uri_fetcher, StreamingFetcher)

      on_exit(fn ->
        Application.put_env(:entrepot, :uri_fetcher, Entrepot.NetworkDisabledFetcher)
        File.rm("tmp/uploader_uri_stream.png")
        File.rm("tmp/uploader_uri_whole.png")
      end)

      %{uri: URI.parse("http://example.com/a.png")}
    end

    test "streams the body to the storage and never calls fetch/2", %{uri: uri} do
      assert {:ok, %Locator{id: id}} =
               DiskUploader.store(uri, :store, name: "uploader_uri_stream.png", fetch_opts: [x: 1])

      assert File.read!("tmp/#{id}") == "streamed"
      assert_received {:fetch_stream_called, ^uri, [x: 1]}
      refute_received :fetch_called
    end

    test "a fetcher with only fetch/2 still stores the whole body", %{uri: uri} do
      Application.put_env(:entrepot, :uri_fetcher, WholeBodyFetcher)

      assert {:ok, %Locator{id: id}} =
               DiskUploader.store(uri, :store, name: "uploader_uri_whole.png")

      assert File.read!("tmp/#{id}") == "whole body"
    end
  end
end
