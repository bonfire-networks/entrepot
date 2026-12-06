defmodule Entrepot.Transform do
  @moduledoc """
  Runs one transform on a `Entrepot.LocalFile`, and gives the file it made.

  This is an optional building block. Nothing here runs unless you call it, and no tool or library is needed unless the transform you give uses it.

  ## Transforms

  A transform is one of these.

    * `:noaction` gives the file as it is.

    * `:skip` gives no file: `{:ok, nil}`.

    * `fn version, file -> {:ok, file} end` is a function that does the work. It gives `{:ok, file}` or `{:error, reason}`.

    * `{function, fn version, file -> extension end}` is the same, with a second function that tells the extension of the file the first one makes. `Entrepot.Versions` uses it to name the version.

    * `{executable, args}` runs an executable with a `Entrepot.Runner`. It writes to a new temp path, with the extension of the input file.

    * `{executable, args, extension}` is the same, with the extension you give for the output file.

    * `{module, function, args}` calls a function of a module, for a tool that is an Elixir library rather than a command.

  ## Commands

  The `executable` is a name, as a string or an atom. `args` is one of these.

    * A list of arguments. The input path goes first and the output path goes last.
    * `fn input, output -> args end`, which gives the whole list of arguments.

  A string of arguments is an error: `{:error, {:string_args_not_supported, executable}}`. This holds for a function that returns a string too. A path with a space in it would be cut in two.

  A command that exits with a non-zero status gives `{:error, {:exit_status, status, output}}`. The output is the last lines of what the command printed, standard error included.

  ## Functions of a module

  `{module, function, args}` calls `module.function(input_path, ...args)`. The function gives one of these.

    * `{:ok, path}`: the path of the file it wrote. The result is a `LocalFile` with that path.
    * `{:ok, %Entrepot.LocalFile{}}`: used as it is.
    * `{:error, reason}`: given as it is.
    * Anything else: `{:error, {:unexpected_result, value}}`.

  The module comes from the caller. This library names none. It tells this form from `{executable, args, extension}` by the second element: a function name is an atom, and the args of a command are a list or a function. A library that gives something else, such as an image struct, goes through a function transform that wraps it.

  Example, as plain code:

      # a command
      Entrepot.Transform.apply({"convert", ["-resize", "100x100"], "jpg"}, file, :thumb)

      # a function of a module, which writes a file and returns its path
      Entrepot.Transform.apply({MyApp.Thumbnailer, :make, [100, [quality: 90]]}, file, :thumb)

  ## Missing tools

  An executable that is not found, or a module or function that is not loaded, gives `{:error, {:missing_executable, tool}}`. The `tool` is the executable's name as a string, or the module.

  ## Options

    * `tool_available?` - replaces the check that a tool is there. It is a function that takes the executable's name or the module and gives a boolean, or a boolean. By default an executable is found with `System.find_executable/1`, and a module with `Code.ensure_loaded?/1` and `function_exported?/3`.
    * `error_lines` - how many of the last lines of a failed command's output to keep. The default is 10.
    * `runner` - the `Entrepot.Runner` module that runs commands. The default is the `:runner` of the `:entrepot` application environment, or `Entrepot.Runners.SystemCmd`.
    * `timeout` - the milliseconds a command has, given to the runner. A runner that can stop a command ends it then, and the result is `{:error, :timeout}`. The default runner does not.
  """

  import Kernel, except: [apply: 3]

  alias Entrepot.LocalFile

  @type transform ::
          :skip
          | :noaction
          | (term(), LocalFile.t() -> {:ok, LocalFile.t() | nil} | {:error, term()})
          | {function(), function()}
          | {atom() | binary(), [binary()] | function()}
          | {atom() | binary(), [binary()] | function(), atom() | binary()}
          | {module(), atom(), list()}

  @doc """
  Runs the `transform` on the `file`. The `version` is given to a function transform. See the module documentation for the transforms, the options and the errors.

  Gives `{:ok, file}`, `{:ok, nil}` for a skipped one, or `{:error, reason}`.
  """
  @spec apply(transform(), LocalFile.t(), term(), keyword()) ::
          {:ok, LocalFile.t() | nil} | {:error, term()}
  def apply(transform, file, version, opts \\ [])
  def apply(:skip, _file, _version, _opts), do: {:ok, nil}
  def apply(:noaction, file, _version, _opts), do: {:ok, file}
  def apply({:noaction}, file, _version, _opts), do: {:ok, file}
  def apply(func, file, version, _opts) when is_function(func, 2), do: func.(version, file)

  def apply({func, _}, file, version, _opts) when is_function(func, 2),
    do: func.(version, file)

  def apply({module, function, args}, file, _version, opts)
      when is_atom(module) and is_atom(function) and is_list(args),
      do: run_function(module, function, args, file, opts)

  def apply({tool, args}, file, _version, opts), do: run(tool, file, args, nil, opts)

  def apply({tool, args, extension}, file, _version, opts),
    do: run(tool, file, args, extension, opts)

  defp run_function(module, function, args, %LocalFile{} = file, opts) do
    call_args = [file.path | args]

    with :ok <-
           ensure_available(module, opts, fn ->
             Code.ensure_loaded?(module) and function_exported?(module, function, length(call_args))
           end) do
      case Kernel.apply(module, function, call_args) do
        {:ok, %LocalFile{} = made} ->
          {:ok, made}

        {:ok, path} when is_binary(path) ->
          {:ok, %LocalFile{file | path: path, is_tempfile?: path != file.path}}

        {:error, _} = error ->
          error

        other ->
          {:error, {:unexpected_result, other}}
      end
    end
  end

  defp run(tool, %LocalFile{} = file, args, extension, opts) do
    new_path = LocalFile.temp_path(extension || file)
    program = to_string(tool)

    with {:ok, args} <- build_args(program, args, file.path, new_path),
         :ok <- ensure_available(program, opts, fn -> !!System.find_executable(program) end) do
      runner = opts[:runner] || Application.get_env(:entrepot, :runner, Entrepot.Runners.SystemCmd)

      case runner.run(program, args, Keyword.take(opts, [:timeout, :error_lines])) do
        {:ok, _output} -> {:ok, %LocalFile{file | path: new_path, is_tempfile?: true}}
        {:error, _} = error -> error
      end
    end
  end

  defp build_args(program, args, input, output) do
    args = if is_function(args, 2), do: args.(input, output), else: args_around(args, input, output)

    if is_list(args), do: {:ok, args}, else: {:error, {:string_args_not_supported, program}}
  end

  defp args_around(args, input, output) when is_list(args), do: [input | args] ++ [output]
  defp args_around(args, _input, _output), do: args

  defp ensure_available(tool, opts, default) do
    available? =
      case opts[:tool_available?] do
        check when is_boolean(check) -> check
        check when is_function(check, 1) -> check.(tool)
        _ -> default.()
      end

    if available?, do: :ok, else: {:error, {:missing_executable, tool}}
  end
end
