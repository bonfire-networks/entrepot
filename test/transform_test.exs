defmodule Entrepot.TransformTest do
  use ExUnit.Case, async: true

  alias Entrepot.{LocalFile, Transform}

  defmodule Tool do
    # functions of a module that take the input path and give the path of the file they wrote
    def copy(input, extra) do
      send(self(), {:called_with, [input, extra]})
      output = LocalFile.temp_path("png")
      with :ok <- File.cp(input, output), do: {:ok, output}
    end

    def made_file(input), do: {:ok, %LocalFile{path: input, file_name: "made.png"}}
    def fail(_input), do: {:error, :tool_failed}
    def other(_input), do: :nope
  end

  setup do
    path = Path.join(System.tmp_dir!(), "transform_test_#{System.unique_integer([:positive])}.png")
    File.write!(path, "some bytes")
    on_exit(fn -> File.rm(path) end)
    {:ok, local: %LocalFile{path: path, file_name: "in.png"}}
  end

  test ":skip gives no file", %{local: local} do
    assert {:ok, nil} = Transform.apply(:skip, local, :default)
  end

  test ":noaction gives the same file", %{local: local} do
    assert {:ok, ^local} = Transform.apply(:noaction, local, :default)
    assert {:ok, ^local} = Transform.apply({:noaction}, local, :default)
  end

  test "a 2-arity function is called with the version and the file", %{local: local} do
    assert {:ok, {:thumb, ^local}} =
             Transform.apply(fn version, f -> {:ok, {version, f}} end, local, :thumb)

    assert {:ok, {:thumb, ^local}} =
             Transform.apply(
               {fn version, f -> {:ok, {version, f}} end, fn _, _ -> :png end},
               local,
               :thumb
             )
  end

  describe "a command" do
    test "with an args function writes a temp file with the same bytes", %{local: local} do
      assert {:ok, %LocalFile{path: out, file_name: "in.png", is_tempfile?: true}} =
               Transform.apply({"cp", fn input, output -> [input, output] end}, local, :default)

      assert out != local.path
      assert File.read!(out) == "some bytes"
      assert Path.extname(out) == ".png"
      File.rm(out)
    end

    test "with a list of args has the input path first and the output path last", %{local: local} do
      assert {:ok, %LocalFile{path: out}} = Transform.apply({"cp", []}, local, :default)
      assert File.read!(out) == "some bytes"
      File.rm(out)

      # ls names each of its arguments that is not a file
      assert {:error, {:exit_status, _, output}} =
               Transform.apply({"ls", ["mid1", "mid2"]}, local, :default)

      assert output =~ "mid1"
      assert output =~ "mid2"
    end

    test "an explicit extension names the temp path", %{local: local} do
      assert {:ok, %LocalFile{path: out, is_tempfile?: true}} =
               Transform.apply({"cp", fn input, output -> [input, output] end, "txt"}, local, :default)

      assert Path.extname(out) == ".txt"
      assert File.read!(out) == "some bytes"
      File.rm(out)
    end

    test "a path with a space in it stays one argument", %{local: local} do
      dir = Path.join(System.tmp_dir!(), "with space #{System.unique_integer([:positive])}")
      File.mkdir_p!(dir)
      spaced = Path.join(dir, "in put.png")
      File.cp!(local.path, spaced)
      on_exit(fn -> File.rm_rf(dir) end)

      assert {:ok, %LocalFile{path: out}} =
               Transform.apply(
                 {"cp", fn input, output -> [input, output] end},
                 %LocalFile{local | path: spaced},
                 :default
               )

      assert File.read!(out) == "some bytes"
      File.rm(out)
    end

    test "string args are an error", %{local: local} do
      assert {:error, {:string_args_not_supported, "cp"}} =
               Transform.apply({"cp", "-p"}, local, :default)

      assert {:error, {:string_args_not_supported, "cp"}} =
               Transform.apply({:cp, "-p", "png"}, local, :default)

      assert {:error, {:string_args_not_supported, "cp"}} =
               Transform.apply({"cp", fn input, output -> "#{input} #{output}" end}, local, :default)
    end

    test "a missing tool is an error, not a raise", %{local: local} do
      assert {:error, {:missing_executable, "no-such-tool"}} =
               Transform.apply({"no-such-tool", ["x"]}, local, :default)

      assert {:error, {:missing_executable, "no-such-tool"}} =
               Transform.apply({:"no-such-tool", ["x"], "png"}, local, :default)
    end
  end

  describe "a tool that exits non-zero" do
    setup %{local: local} do
      lines = Enum.map_join(1..30, "\\n", &"line #{&1}")
      transform = {"sh", fn _, _ -> ["-c", "printf '#{lines}\\n'; exit 3"] end}
      {:ok, local: local, transform: transform}
    end

    test "gives its status and the last 10 lines of its output", %{local: local, transform: transform} do
      assert {:error, {:exit_status, 3, output}} = Transform.apply(transform, local, :default)
      lines = String.split(output, "\n")
      assert length(lines) == 10
      assert List.last(lines) == "line 30"
      assert hd(lines) == "line 21"
    end

    test "gives the number of lines of the error_lines option", %{local: local, transform: transform} do
      assert {:error, {:exit_status, 3, "line 29\nline 30"}} =
               Transform.apply(transform, local, :default, error_lines: 2)
    end

    test "gives a short output whole", %{local: local} do
      assert {:error, {:exit_status, _, output}} =
               Transform.apply({"cp", fn input, _ -> [input, "/no/such/dir/out"] end}, local, :default)

      assert output =~ "/no/such/dir/out"
    end
  end

  describe "a function of a module, as {module, function, args}" do
    test "is called with the input path first, and gives the file it returns", %{local: local} do
      assert {:ok, %LocalFile{path: out, is_tempfile?: true}} =
               Transform.apply({Tool, :copy, ["extra"]}, local, :default)

      assert File.read!(out) == "some bytes"
      assert_received {:called_with, [_input, "extra"]}
      File.rm(out)
    end

    test "can give a LocalFile", %{local: local} do
      assert {:ok, %LocalFile{file_name: "made.png"}} =
               Transform.apply({Tool, :made_file, []}, local, :default)
    end

    test "is not mistaken for a command with an extension", %{local: local} do
      assert {:ok, %LocalFile{path: out}} = Transform.apply({:cp, [], :png}, local, :default)
      File.rm(out)
    end

    test "gives the error it returns", %{local: local} do
      assert {:error, :tool_failed} = Transform.apply({Tool, :fail, []}, local, :default)
    end

    test "gives an error for anything else it returns", %{local: local} do
      assert {:error, {:unexpected_result, :nope}} =
               Transform.apply({Tool, :other, []}, local, :default)
    end

    test "a module that is not loaded is a missing tool", %{local: local} do
      assert {:error, {:missing_executable, Entrepot.NoSuchTool}} =
               Transform.apply({Entrepot.NoSuchTool, :run, ["x"]}, local, :default)
    end

    test "a function the module does not have is a missing tool", %{local: local} do
      assert {:error, {:missing_executable, Tool}} =
               Transform.apply({Tool, :no_such_function, []}, local, :default)
    end
  end

  describe "tool_available? option" do
    test "replaces the check for a command, and is given its name", %{local: local} do
      test_pid = self()

      available? = fn tool ->
        send(test_pid, {:checked, tool})
        false
      end

      assert {:error, {:missing_executable, "cp"}} =
               Transform.apply({"cp", ["-p"]}, local, :default, tool_available?: available?)

      assert_received {:checked, "cp"}
    end

    test "replaces the check for a module, and is given the module", %{local: local} do
      test_pid = self()

      available? = fn tool ->
        send(test_pid, {:checked, tool})
        false
      end

      assert {:error, {:missing_executable, Tool}} =
               Transform.apply({Tool, :made_file, []}, local, :default,
                 tool_available?: available?
               )

      assert_received {:checked, Tool}
    end

    test "can make an available tool pass", %{local: local} do
      assert {:ok, %LocalFile{path: out}} =
               Transform.apply({"cp", []}, local, :default, tool_available?: fn _ -> true end)

      File.rm(out)
    end
  end
end

defmodule Entrepot.TransformRunnerTest do
  # not async: one test sets the application environment, which all tests share
  use ExUnit.Case, async: false

  alias Entrepot.{LocalFile, Transform}

  defmodule MockRunner do
    @behaviour Entrepot.Runner

    @impl true
    def run(command, args, opts) do
      send(self(), {:ran, command, args, opts})
      Process.get(:mock_result, {:ok, ""})
    end
  end

  setup do
    {:ok, local: %LocalFile{path: "/tmp/in.png", file_name: "in.png"}}
  end

  test "a command goes through the runner option with its command, args and options", %{local: local} do
    assert {:ok, %LocalFile{path: out, is_tempfile?: true}} =
             Transform.apply({"tool", ["-x"], "jpg"}, local, :default,
               runner: MockRunner,
               timeout: 1234,
               error_lines: 3,
               tool_available?: true
             )

    assert_received {:ran, "tool", ["/tmp/in.png", "-x", ^out], opts}
    assert opts[:timeout] == 1234
    assert opts[:error_lines] == 3
    assert Path.extname(out) == ".jpg"
  end

  test "an exit status from the runner is the error", %{local: local} do
    Process.put(:mock_result, {:error, {:exit_status, 2, "bad"}})

    assert {:error, {:exit_status, 2, "bad"}} =
             Transform.apply({"tool", []}, local, :default, runner: MockRunner, tool_available?: true)
  end

  test "a timeout from the runner is the error", %{local: local} do
    Process.put(:mock_result, {:error, :timeout})

    assert {:error, :timeout} =
             Transform.apply({"tool", []}, local, :default, runner: MockRunner, tool_available?: true)
  end

  test "the runner of the application environment is used when no option is given", %{local: local} do
    Application.put_env(:entrepot, :runner, MockRunner)
    on_exit(fn -> Application.delete_env(:entrepot, :runner) end)

    assert {:ok, _} = Transform.apply({"tool", []}, local, :default, tool_available?: true)
    assert_received {:ran, "tool", _, _}
  end

  test "without either, the default runner runs the command", %{local: local} do
    assert {:error, {:exit_status, 3, _}} =
             Transform.apply({"sh", fn _, _ -> ["-c", "exit 3"] end}, local, :default)
  end
end
