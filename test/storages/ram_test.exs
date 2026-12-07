defmodule Entrepot.Storages.RAMTest do
  use ExUnit.Case

  alias Entrepot.Storages.RAM
  alias Entrepot.{MockUpload, UnreadableUpload}

  describe "put/1" do
    test "returns success tuple" do
      assert {:ok, _} = RAM.put(%MockUpload{})
    end

    test "returns the error when the upload cannot be read" do
      assert {:error, "cannot read"} = RAM.put(%UnreadableUpload{})
    end

    test "puts a function stream of 3 chunks, read/1 gives them joined" do
      upload = Entrepot.StreamUpload.new(["one ", "two ", "three"], name: "streamed")

      assert {:ok, id} = RAM.put(upload)
      assert {:ok, "one two three"} = RAM.read(id)
      assert String.ends_with?(id, "/streamed")
    end

    test "a stream that raises gives the exception and leaves no process" do
      before = length(Process.list())
      upload = Entrepot.StreamUpload.new(["a", "b", "c"], raise_after: 2)

      assert {:error, %RuntimeError{message: "stream failed"}} = RAM.put(upload)
      assert length(Process.list()) == before
    end

    test "prefixes id with pid serialization" do
      {:ok, id} = RAM.put(%MockUpload{})

      [serialized_pid, _] = String.split(id, "/")

      assert serialized_pid
             |> Base.url_decode64!()
             |> :erlang.binary_to_term()
    end

    test "suffixes id with name" do
      {:ok, id} = RAM.put(%MockUpload{})

      [_, name] = String.split(id, "/")

      assert name == "hi"
    end
  end

  describe "clone/1" do
    test "returns success tuple" do
      assert {:ok, _} = RAM.clone("fakepid/path", "/new_path/name")
    end

    test "replaces existing path" do
      assert {:ok, "fakepid/new_path/name"} =
               RAM.clone("fakepid/path/to/existing", "/new_path/name")
    end
  end

  describe "delete/1" do
    setup :build_ram_file

    test "returns success atom", %{id: id} do
      assert :ok = RAM.delete(id)
    end
  end

  describe "read/1" do
    setup :build_ram_file

    test "returns success tuple", %{id: id} do
      assert {:ok, _} = RAM.read(id)
    end

    test "returns file contents", %{id: id} do
      assert {_, "some data"} = RAM.read(id)
    end
  end

  describe "stream/1" do
    setup :build_ram_file

    test "result can be enumerated", %{id: id} do
      assert ["some data"] = id |> RAM.stream() |> Enum.to_list()
    end
  end

  describe "exists?/2" do
    test "is true after put and false after delete" do
      {:ok, id} = RAM.put(%MockUpload{})

      assert RAM.exists?(id)

      :ok = RAM.delete(id)

      refute RAM.exists?(id)
    end
  end

  defp build_ram_file(_context) do
    {:ok, pid} = StringIO.open("some data")

    serialized_pid =
      pid
      |> :erlang.term_to_binary()
      |> Base.url_encode64()

    %{id: Path.join(serialized_pid, "hi")}
  end
end
