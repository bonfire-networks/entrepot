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

  describe "exists?/2" do
    test "is true for a file and false for none" do
      File.write!("tmp/exists_path", "data")
      on_exit(fn -> File.rm!("tmp/exists_path") end)

      assert Disk.exists?("exists_path")
      refute Disk.exists?("no_such_path")
    end

    test "is false for a directory" do
      File.mkdir_p!("tmp/exists_dir")
      on_exit(fn -> File.rm_rf!("tmp/exists_dir") end)

      refute Disk.exists?("exists_dir")
    end
  end

  describe "list/2" do
    test "lists the ids under a prefix, at any depth, and not another prefix's" do
      File.mkdir_p!("tmp/list_a/sub")
      File.mkdir_p!("tmp/list_b")
      File.write!("tmp/list_a/one", "1")
      File.write!("tmp/list_a/sub/two", "2")
      File.write!("tmp/list_b/other", "3")
      on_exit(fn -> File.rm_rf!("tmp/list_a") && File.rm_rf!("tmp/list_b") end)

      assert {:ok, ids} = Disk.list("list_a/")
      assert Enum.sort(ids) == ["list_a/one", "list_a/sub/two"]
    end

    test "is an empty list for a prefix with nothing under it" do
      assert {:ok, []} = Disk.list("list_none/")
    end
  end
end
