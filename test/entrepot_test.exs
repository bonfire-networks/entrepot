defmodule EntrepotTest do
  use ExUnit.Case

  import Mox

  alias Entrepot.{Locator, ExAwsMock, StreamUpload}
  alias Entrepot.Storages.{Disk, RAM, S3}

  setup :verify_on_exit!

  # a file on Disk under the test root, removed afterwards
  defp disk_file(name, bytes) do
    path = Path.join("tmp", name)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, bytes)
    on_exit(fn -> File.rm_rf!(Path.dirname(path)) end)
    path
  end

  # what ExAws would do with a multipart upload: read its source in the calling process
  defp stub_requests(test_pid, source_exists \\ true) do
    stub(ExAwsMock, :request, fn
      %ExAws.S3.Upload{} = op, config ->
        send(test_pid, {:upload, op.bucket, op.path, Enum.to_list(op.src), config})
        {:ok, :done}

      %{http_method: :head}, config ->
        send(test_pid, {:head, config})

        if source_exists,
          do: {:ok, %{}},
          else: {:error, {:http_error, 404, %{body: "", headers: []}}}

      %{http_method: :put, headers: %{"x-amz-copy-source" => source}} = op, _config ->
        send(test_pid, {:copy, op.bucket, op.path, source})
        {:ok, %{}}

      other, _ ->
        send(test_pid, {:other_request, other})
        {:ok, nil}
    end)
  end

  describe "copy/3" do
    test "a file on the same storage (not S3) raises with a message that names clone" do
      disk_file("m1/same.bin", "x")

      assert_raise RuntimeError, ~r/clone/, fn ->
        Entrepot.copy(%Locator{id: "m1/same.bin", storage: Disk}, Disk)
      end
    end

    test "Disk to RAM gives the same bytes and keeps the metadata" do
      bytes = :crypto.strong_rand_bytes(2_000)
      disk_file("m1/a/pic.bin", bytes)

      source = %Locator{
        id: "m1/a/pic.bin",
        storage: Disk,
        metadata: %{thumbnail: "m1/a/thumb.bin", blurhash: "LEHV6n"}
      }

      assert {:ok, %Locator{storage: RAM, id: id, metadata: metadata}} =
               Entrepot.copy(source, RAM)

      assert {:ok, ^bytes} = RAM.read(id)
      assert metadata.thumbnail == "m1/a/thumb.bin"
      assert metadata.blurhash == "LEHV6n"
      assert metadata.copied_from == Disk
    end

    test "Disk to S3 sends the file as one upload under the id, with no leading slash" do
      bytes = :crypto.strong_rand_bytes(3_000)
      disk_file("m1/b/pic.bin", bytes)
      stub_requests(self())

      assert {:ok, %Locator{storage: S3, id: "m1/b/pic.bin"}} =
               Entrepot.copy(%Locator{id: "m1/b/pic.bin", storage: Disk}, S3, bucket: "dst")

      assert_received {:upload, "dst", "m1/b/pic.bin", parts, _}
      assert Enum.join(parts) == bytes
    end

    test "a bare name (no directory) gives no leading slash either" do
      disk_file("m1-bare.bin", "abc")
      stub_requests(self())

      assert {:ok, %Locator{id: "m1-bare.bin"}} =
               Entrepot.copy(%Locator{id: "m1-bare.bin", storage: Disk}, S3, bucket: "dst")

      assert_received {:upload, "dst", "m1-bare.bin", ["abc"], _}
      on_exit(fn -> File.rm("tmp/m1-bare.bin") end)
    end

    test "S3 to Disk writes the streamed bytes under the id" do
      stub_requests(self())
      stub(ExAwsMock, :stream!, fn _op, _config -> Stream.map(["abc", "def", "ghi"], & &1) end)
      on_exit(fn -> File.rm_rf!("tmp/m1") end)

      assert {:ok, %Locator{storage: Disk, id: "m1/c/from_s3.bin"}} =
               Entrepot.copy(%Locator{id: "m1/c/from_s3.bin", storage: S3}, Disk, bucket: "src")

      assert File.read!("tmp/m1/c/from_s3.bin") == "abcdefghi"
    end

    test "a missing Disk source gives an error and writes nothing to RAM or S3" do
      stub_requests(self())

      assert {:error, _} = Entrepot.copy(%Locator{id: "m1/none/missing.bin", storage: Disk}, RAM)

      assert {:error, _} =
               Entrepot.copy(%Locator{id: "m1/none/missing.bin", storage: Disk}, S3, bucket: "dst")

      refute_received {:upload, _, _, _, _}
    end

    test "a missing S3 source gives an error and writes nothing to Disk" do
      stub_requests(self(), false)
      stub(ExAwsMock, :stream!, fn _, _ -> flunk("a missing source must not be streamed") end)
      on_exit(fn -> File.rm_rf!("tmp/m1") end)

      assert {:error, _} =
               Entrepot.copy(%Locator{id: "m1/none/s3.bin", storage: S3}, Disk, bucket: "src")

      refute File.exists?("tmp/m1/none/s3.bin")
    end

    test "a source stream that raises midway gives the error and leaves nothing on Disk" do
      stub_requests(self())

      stub(ExAwsMock, :stream!, fn _, _ ->
        Stream.resource(
          fn -> 0 end,
          fn
            2 -> raise "source failed"
            n -> {["chunk"], n + 1}
          end,
          fn _ -> :ok end
        )
      end)

      on_exit(fn -> File.rm_rf!("tmp/m1") end)

      assert {:error, %RuntimeError{message: "source failed"}} =
               Entrepot.copy(%Locator{id: "m1/d/mid.bin", storage: S3}, Disk, bucket: "src")

      assert Path.wildcard("tmp/m1/d/*") == []
    end

    test "the parts sent to S3 are at least part_size, but the last" do
      bytes = for i <- 1..40, into: "", do: String.duplicate(<<i>>, 100)
      chunks = for <<chunk::binary-size(100) <- bytes>>, do: chunk
      {:ok, ram_id} = RAM.put(StreamUpload.new(chunks, name: "r.bin"))
      stub_requests(self())

      assert {:ok, %Locator{storage: S3}} =
               Entrepot.copy(%Locator{id: ram_id, storage: RAM}, S3, bucket: "dst", part_size: 1_024)

      assert_received {:upload, "dst", _key, parts, _}
      {last, init} = List.pop_at(parts, -1)
      assert Enum.all?(init, &(byte_size(&1) >= 1_024))
      assert byte_size(last) > 0
      assert Enum.join(parts) == bytes
    end

    test "S3 to S3 with the same endpoint and credentials is one server-side copy" do
      stub_requests(self())
      stub(ExAwsMock, :stream!, fn _, _ -> flunk("a server-side copy must not stream") end)

      assert {:ok, %Locator{storage: S3, id: "m1/e/pic.png", metadata: %{copied_from: S3}}} =
               Entrepot.copy(%Locator{id: "m1/e/pic.png", storage: S3}, S3,
                 bucket: "dst",
                 source: [bucket: "src"]
               )

      assert_received {:copy, "dst", "m1/e/pic.png", copy_source}
      assert copy_source =~ "src"
      assert copy_source =~ "m1/e/pic.png"
      refute_received {:upload, _, _, _, _}
    end

    test "S3 to S3 with other credentials streams through us, each side with its own" do
      test_pid = self()
      stub_requests(test_pid)

      stub(ExAwsMock, :stream!, fn _op, config ->
        send(test_pid, {:stream_config, config})
        ["one", "two"]
      end)

      assert {:ok, %Locator{storage: S3, id: "m1/f/pic.png"}} =
               Entrepot.copy(%Locator{id: "m1/f/pic.png", storage: S3}, S3,
                 bucket: "dst",
                 access_key_id: "DEST_KEY",
                 secret_access_key: "DEST_SECRET",
                 source: [bucket: "src", access_key_id: "SRC_KEY", secret_access_key: "SRC_SECRET"]
               )

      assert_received {:stream_config, stream_config}
      assert stream_config[:access_key_id] == "SRC_KEY"
      assert stream_config[:secret_access_key] == "SRC_SECRET"

      assert_received {:upload, "dst", "m1/f/pic.png", ["onetwo"], upload_config}
      assert upload_config[:access_key_id] == "DEST_KEY"
      refute_received {:copy, _, _, _}
    end
  end

end
