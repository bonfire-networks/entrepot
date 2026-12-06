defmodule Entrepot.VersionsTest do
  use ExUnit.Case, async: true

  alias Entrepot.{LocalFile, Locator, Versions}
  alias Entrepot.Storages.{Disk, S3}

  import Mox
  setup :verify_on_exit!

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    path = Path.join(dir, "abc123.png")
    File.write!(path, "some bytes")
    {:ok, local: %LocalFile{path: path, file_name: "abc123.png"}}
  end

  describe "process/3" do
    test "gives each version's path and its <name>.<extension>", %{local: local} do
      transform = fn
        :default, _ ->
          :noaction

        :thumb, _ ->
          fn _version, %LocalFile{} = f ->
            {:ok, %LocalFile{f | path: "/tmp/thumb", is_tempfile?: true}}
          end

        :preview, _ ->
          {"cp", fn input, output -> [input, output] end, "webp"}

        :poster, _ ->
          {fn _version, f -> {:ok, f} end, fn _version, _f -> :jpg end}
      end

      assert {:ok, versions} =
               Versions.process([:default, :thumb, :preview, :poster], local, transform: transform)

      assert versions.default == %{path: local.path, filename: "abc123.png"}
      assert %{path: "/tmp/thumb", filename: "abc123.png"} = versions.thumb
      assert %{filename: "abc123.webp", path: preview} = versions.preview
      assert Path.extname(preview) == ".webp"
      assert File.read!(preview) == "some bytes"
      assert %{filename: "abc123.jpg"} = versions.poster
      File.rm(preview)
    end

    test "a skipped version is left out", %{local: local} do
      transform = fn
        :default, _ -> :noaction
        :thumb, _ -> :skip
      end

      assert {:ok, versions} = Versions.process([:default, :thumb], local, transform: transform)
      assert Map.keys(versions) == [:default]
    end

    test "the file-name function names the versions", %{local: local} do
      assert {:ok, %{default: %{filename: "abc123_default.png"}}} =
               Versions.process([:default], local,
                 transform: fn _, _ -> :noaction end,
                 file_name: fn version, f ->
                   Path.basename(f.file_name, Path.extname(f.file_name)) <> "_#{version}"
                 end
               )
    end

    test "an error is given for the version that has it", %{local: local} do
      transform = fn
        :default, _ -> :noaction
        :thumb, _ -> {"no-such-tool", ["x"]}
      end

      assert {:error, [thumb: {:missing_executable, "no-such-tool"}]} =
               Versions.process([:default, :thumb], local, transform: transform)
    end

    test "when a version fails, the temp files of the other versions are removed", %{local: local} do
      test_pid = self()

      makes_temp = fn ->
        fn _version, %LocalFile{} = f ->
          temp = LocalFile.temp_path("png")
          File.write!(temp, "made")
          send(test_pid, {:temp, temp})
          {:ok, %LocalFile{f | path: temp, is_tempfile?: true}}
        end
      end

      transform = fn
        :default, _ -> makes_temp.()
        :thumb, _ -> makes_temp.()
        :broken, _ -> {"cp", fn input, _ -> [input, "/no/such/dir/out"] end}
      end

      assert {:error, [broken: {:exit_status, _, _}]} =
               Versions.process([:default, :thumb, :broken], local, transform: transform)

      assert_received {:temp, temp1}
      assert_received {:temp, temp2}
      refute File.exists?(temp1)
      refute File.exists?(temp2)
      assert File.exists?(local.path)
    end

    test "when a version fails, a :noaction version's file is not removed", %{local: local} do
      transform = fn
        :default, _ -> :noaction
        :broken, _ -> {"no-such-tool", ["x"]}
      end

      assert {:error, _} = Versions.process([:default, :broken], local, transform: transform)
      assert File.exists?(local.path)
    end

    test "the error_lines option is passed on to the transforms", %{local: local} do
      transform = fn _, _ -> {"sh", fn _, _ -> ["-c", "printf 'a\\nb\\nc\\n'; exit 2"] end} end

      assert {:error, [default: {:exit_status, 2, "b\nc"}]} =
               Versions.process([:default], local, transform: transform, error_lines: 2)
    end

    test "with async, a version that takes longer than the timeout is an error, not a hang", %{
      local: local
    } do
      transform = fn
        :default, _ ->
          :noaction

        :slow, _ ->
          fn _version, f ->
            Process.sleep(2_000)
            {:ok, f}
          end
      end

      {time, result} =
        :timer.tc(fn ->
          Versions.process([:default, :slow], local, transform: transform, async: true, timeout: 100)
        end)

      assert {:error, [slow: :timeout]} = result
      assert time < 1_000_000
    end

    test "with async, versions that finish in time are all given", %{local: local} do
      assert {:ok, %{default: _, thumb: _}} =
               Versions.process([:default, :thumb], local,
                 transform: fn _, _ -> :noaction end,
                 async: true,
                 timeout: 1_000
               )
    end

    test "with async, the spawn option starts each task", %{local: local} do
      test_pid = self()

      spawn_fun = fn fun ->
        send(test_pid, :spawned)
        Task.async(fun)
      end

      assert {:ok, _} =
               Versions.process([:default], local,
                 transform: fn _, _ -> :noaction end,
                 async: true,
                 spawn: spawn_fun
               )

      assert_received :spawned
    end
  end

  describe "variant/3" do
    test "from a Disk locator, runs the transform on the stored file and leaves it as it is", %{
      tmp_dir: dir
    } do
      File.mkdir_p!(Path.join(dir, "up"))
      stored = Path.join(dir, "up/stored.png")
      File.write!(stored, "stored bytes")
      locator = %Locator{id: "up/stored.png", storage: Disk}

      assert {:ok, %LocalFile{path: out, is_tempfile?: true}} =
               Versions.variant(locator, {"cp", fn input, output -> [input, output] end, "webp"},
                 storage_opts: [root_dir: dir]
               )

      assert Path.extname(out) == ".webp"
      assert File.read!(out) == "stored bytes"
      assert File.read!(stored) == "stored bytes"
      File.rm(out)
    end

    test ":noaction on a Disk locator gives the stored file itself", %{tmp_dir: dir} do
      stored = Path.join(dir, "stored.png")
      File.write!(stored, "stored bytes")
      locator = %Locator{id: "stored.png", storage: Disk}

      assert {:ok, %LocalFile{path: path, file_name: "stored.png"}} =
               Versions.variant(locator, :noaction, storage_opts: [root_dir: dir])

      assert Path.expand(path) == Path.expand(stored)
    end

    test "from a missing Disk file, gives :not_found", %{tmp_dir: dir} do
      locator = %Locator{id: "nope.png", storage: Disk}

      assert {:error, :not_found} =
               Versions.variant(locator, :noaction, storage_opts: [root_dir: dir])
    end

    test "from an S3 locator, downloads to a temp file, transforms it and removes the download" do
      stub(Entrepot.ExAwsMock, :request, fn _, _ -> {:ok, %{body: "s3 bytes"}} end)
      locator = %Locator{id: "up/remote.png", storage: S3}
      test_pid = self()

      transform = fn _version, %LocalFile{} = f ->
        send(test_pid, {:input, f.path})
        {:ok, %LocalFile{f | path: LocalFile.temp_path("webp"), is_tempfile?: true}}
      end

      assert {:ok, %LocalFile{path: out}} = Versions.variant(locator, transform, [])

      assert_received {:input, input}
      assert Path.extname(input) == ".png"
      refute File.exists?(input)
      refute input == out
    end

    test "from an S3 locator, the transform reads the downloaded bytes" do
      stub(Entrepot.ExAwsMock, :request, fn _, _ -> {:ok, %{body: "s3 bytes"}} end)
      locator = %Locator{id: "up/remote.png", storage: S3}

      assert {:ok, %LocalFile{path: out}} =
               Versions.variant(locator, {"cp", fn input, output -> [input, output] end, "webp"}, [])

      assert File.read!(out) == "s3 bytes"
      File.rm(out)
    end

    test "from an S3 locator that is missing, gives :not_found" do
      stub(Entrepot.ExAwsMock, :request, fn _, _ -> {:error, {:http_error, 404, %{}}} end)

      assert {:error, :not_found} =
               Versions.variant(%Locator{id: "up/nope.png", storage: S3}, :noaction, [])
    end
  end
end

defmodule Entrepot.VersionsRunnerTest do
  use ExUnit.Case, async: true

  alias Entrepot.{LocalFile, Versions}

  defmodule MockRunner do
    @behaviour Entrepot.Runner

    @impl true
    def run(command, args, opts) do
      send(Process.get(:test_pid) || self(), {:ran, command, args, opts})
      {:error, :timeout}
    end
  end

  setup do
    {:ok, local: %LocalFile{path: "/tmp/in.png", file_name: "in.png"}}
  end

  @transform {"tool", ["-x"]}

  test "process/3 gives the runner and, with async, the timeout", %{local: local} do
    assert {:error, [default: :timeout]} =
             Versions.process([:default], local,
               transform: fn _, _ -> @transform end,
               runner: MockRunner,
               tool_available?: true,
               async: true,
               timeout: 4321,
               error_lines: 4,
               spawn: fn fun ->
                 test = self()
                 Task.async(fn ->
                   Process.put(:test_pid, test)
                   fun.()
                 end)
               end
             )

    assert_received {:ran, "tool", _, opts}
    assert opts[:timeout] == 4321
    assert opts[:error_lines] == 4
  end

  test "process/3 without async gives the runner no timeout", %{local: local} do
    Process.put(:test_pid, self())

    assert {:error, [default: :timeout]} =
             Versions.process([:default], local,
               transform: fn _, _ -> @transform end,
               runner: MockRunner,
               tool_available?: true,
               timeout: 4321
             )

    assert_received {:ran, "tool", _, opts}
    assert opts[:timeout] == nil
  end

  @tag :tmp_dir
  test "variant/3 gives the runner and the timeout", %{tmp_dir: dir} do
    Process.put(:test_pid, self())
    File.write!(Path.join(dir, "in.png"), "x")
    locator = %Entrepot.Locator{id: "in.png", storage: Entrepot.Storages.Disk}

    assert {:error, :timeout} =
             Versions.variant(locator, @transform,
               storage_opts: [root_dir: dir],
               runner: MockRunner,
               tool_available?: true,
               timeout: 777
             )

    assert_received {:ran, "tool", _, opts}
    assert opts[:timeout] == 777
  end
end
