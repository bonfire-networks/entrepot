defmodule Entrepot.Storages.DiskTest do
  use ExUnit.Case

  alias Entrepot.Storages.Disk
  alias Entrepot.MockUpload

  describe "put/1" do
    test "returns success tuple" do
      assert {:ok, _} = Disk.put(%MockUpload{})

      on_exit(fn -> File.rm!("tmp/hi") end)
    end

    test "writes file to path from name" do
      Disk.put(%MockUpload{name: "subdir/name"})

      assert File.exists?("tmp/subdir/name")

      on_exit(fn -> File.rm!("tmp/subdir/name") end)
    end

    test "writes file to path with prefix" do
      Disk.put(%MockUpload{name: "name"}, prefix: "subdir")

      assert File.exists?("tmp/subdir/name")

      on_exit(fn -> File.rm!("tmp/subdir/name") end)
    end

    test "returns error when file already exists" do
      File.write!("tmp/name", "data")

      assert {:error, _} = Disk.put(%MockUpload{name: "name"})

      on_exit(fn -> File.rm!("tmp/name") end)
    end

    test "overwrites existing file when force is set to true" do
      file = "tmp/name"

      File.write!(file, "data")

      Disk.put(%MockUpload{name: "name", content: "new", path: file}, force: true)

      assert "new" = File.read!(file)

      on_exit(fn -> File.rm!(file) end)
    end
  end

  describe "read/1" do
    test "returns success tuple with data" do
      File.write!("tmp/path", "data")

      assert {:ok, "data"} = Disk.read("path")

      on_exit(fn -> File.rm!("tmp/path") end)
    end

    test "returns :not_found when there is no file" do
      assert {:error, :not_found} = Disk.read("no_such_file")
    end
  end

  describe "stream/2" do
    test "streams the whole file with no options" do
      File.write!("tmp/stream_path", "data")

      assert "data" = "stream_path" |> Disk.stream() |> Enum.join()

      on_exit(fn -> File.rm!("tmp/stream_path") end)
    end

    test "uses the chunk size given in chunk_size" do
      File.write!("tmp/stream_path", "data")

      chunks = "stream_path" |> Disk.stream(chunk_size: 1) |> Enum.to_list()

      assert length(chunks) == byte_size("data")
      assert "data" = Enum.join(chunks)

      on_exit(fn -> File.rm!("tmp/stream_path") end)
    end

    test "passes stream_opts to File.stream! as modes" do
      File.write!("tmp/stream_path", "data")

      assert "data" = "stream_path" |> Disk.stream(stream_opts: [:read_ahead]) |> Enum.join()

      on_exit(fn -> File.rm!("tmp/stream_path") end)
    end
  end

  describe "clone/1" do
    test "returns success tuple with data" do
      File.write!("tmp/path", "data")

      assert {:ok, "new_path"} = Disk.clone("/path", "new_path")

      on_exit(fn -> File.rm!("tmp/new_path") end)
    end

    test "creates path" do
      File.write!("tmp/path", "data")

      assert {:ok, "subdir/new_path"} = Disk.clone("path", "subdir/new_path")

      on_exit(fn -> File.rm!("tmp/subdir/new_path") end)
    end
  end
end
