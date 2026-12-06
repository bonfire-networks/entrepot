defmodule Entrepot.Runners.SystemCmd do
  @moduledoc """
  The default `Entrepot.Runner`. It runs the command with `System.cmd/3`, with standard error merged into standard output.

  It can not stop a command that runs past the `timeout`: `System.cmd/3` can not be interrupted, and a process that is killed leaves the operating system process running. So this runner ignores the `timeout` and never gives `{:error, :timeout}`. With `Entrepot.Versions.process/3` and `async: true` the version still gives `:timeout` after its time, but the command keeps running until it ends. Use a runner that kills the process if that matters.
  """

  @behaviour Entrepot.Runner

  @impl true
  def run(command, args, opts \\ []) do
    {output, status} = System.cmd(command, args, stderr_to_stdout: true)
    Entrepot.Runner.result(output, status, opts)
  end
end
