defmodule Entrepot.Runners.SystemCmdTest do
  use ExUnit.Case, async: true

  alias Entrepot.Runners.SystemCmd

  test "gives the output of a command that exits with 0, standard error included" do
    assert {:ok, "out\nerr\n"} = SystemCmd.run("sh", ["-c", "echo out; echo err >&2"], [])
  end

  test "gives the status and the last error_lines lines of the output" do
    script = "for i in 1 2 3 4 5; do echo line$i; done; exit 3"

    assert {:error, {:exit_status, 3, "line4\nline5"}} =
             SystemCmd.run("sh", ["-c", script], error_lines: 2)
  end

  test "keeps 10 lines by default" do
    script = "for i in $(seq 1 15); do echo line$i; done; exit 1"
    assert {:error, {:exit_status, 1, output}} = SystemCmd.run("sh", ["-c", script], [])
    assert String.split(output, "\n") == Enum.map(6..15, &"line#{&1}")
  end

  test "keeps all the output with error_lines :infinity" do
    script = "for i in $(seq 1 15); do echo line$i; done; exit 1"

    assert {:error, {:exit_status, 1, output}} =
             SystemCmd.run("sh", ["-c", script], error_lines: :infinity)

    assert length(String.split(output, "\n", trim: true)) == 15
  end

  test "can not time out: it waits for the command" do
    assert {:ok, _} = SystemCmd.run("sleep", ["0.3"], timeout: 50)
  end

  test "implements the runner behaviour" do
    assert Entrepot.Runner in (SystemCmd.module_info(:attributes)[:behaviour] || [])
  end
end
