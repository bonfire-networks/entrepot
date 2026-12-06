defmodule Entrepot.LocalFileTest do
  use ExUnit.Case, async: true

  alias Entrepot.LocalFile

  setup do
    path = Path.join(System.tmp_dir!(), "local_file_test_#{System.unique_integer([:positive])}.png")
    File.write!(path, "x")
    on_exit(fn -> File.rm(path) end)
    {:ok, path: path}
  end

  describe "new/1" do
    test "takes the file name from the path's basename", %{path: path} do
      assert {:ok, %LocalFile{path: ^path, file_name: name, is_tempfile?: nil}} = LocalFile.new(path)
      assert name == Path.basename(path)
    end

    test "takes the file name from an upload map", %{path: path} do
      assert {:ok, %LocalFile{path: ^path, file_name: "photo.png"}} =
               LocalFile.new(%{path: path, filename: "photo.png"})
    end

    test "refuses a path that does not exist" do
      assert {:error, :invalid_file_path} = LocalFile.new("/no/such/file.png")
      assert {:error, :invalid_file_path} = LocalFile.new(%{path: "/no/such", filename: "x"})
    end
  end

  describe "temp_path/1" do
    test "ends in the extension, under the system temp dir" do
      path = LocalFile.temp_path("webp")
      assert String.ends_with?(path, ".webp")
      assert Path.dirname(path) == Path.dirname(Path.join(System.tmp_dir(), "x"))
    end

    test "takes the extension of a file, or none" do
      assert LocalFile.temp_path(%LocalFile{path: "/a/b.jpg"}) |> String.ends_with?(".jpg")
      assert LocalFile.temp_path() |> Path.extname() == ""
    end

    test "does not repeat a dot, and gives a new path each time" do
      assert LocalFile.temp_path(".png") |> String.ends_with?(".png")
      refute LocalFile.temp_path(".png") |> String.ends_with?("..png")
      refute LocalFile.temp_path("png") == LocalFile.temp_path("png")
    end

    test "takes the directory as an option" do
      assert Path.dirname(LocalFile.temp_path("png", tmp_dir: "/custom")) == "/custom"
    end
  end
end
