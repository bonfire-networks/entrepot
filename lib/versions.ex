defmodule Entrepot.Versions do
  @moduledoc """
  Makes versions of a file, such as a thumbnail or a poster frame. Each version is the result of one `Entrepot.Transform`.

  This is an optional building block. Nothing here runs unless you call it, and no tool or library is needed unless a transform you give uses it.

  There are two functions.

    * `process/3` makes all the versions of a file you hold on the local disk.
    * `variant/3` makes one version of a file that is already stored.

  Neither stores anything. You name the results and put them where you want.
  """

  alias Entrepot.{LocalFile, Transform}

  @default_timeout 15_000

  @doc """
  Makes each of the `versions` of a `Entrepot.LocalFile`.

  The versions are any list of terms, usually atoms such as `[:default, :thumbnail]`. The `transform` option gives the transform of each, as a function `fn version, file -> transform end`. See `Entrepot.Transform` for the transforms.

  ## Results

    * `{:ok, %{version => %{path: path, filename: filename}}}`. A version whose transform is `:skip` is left out of the map.
    * `{:error, [{version, reason}]}`, with one entry for each version that failed. A `reason` is what `Entrepot.Transform.apply/4` gave, such as `{:missing_executable, tool}` or `{:exit_status, status, output}`. It is `:timeout` for a task that took too long, and `{:exit, reason}` for one that crashed.

  When a version fails, the temp files that the other versions made are removed. The file you gave is never removed.

  ## File names

  The file name of a version has two parts.

    * The name comes from the `file_name` option. By default it is the file's own name without its extension.
    * The extension comes from the transform. It is the one a transform gives (`{executable, args, extension}`, or `{function, fn version, file -> extension end}`). Otherwise it is the extension of the file's own name.

  ## Options

    * `transform` - required. The function that gives the transform of a version.
    * `file_name` - `fn version, file -> name end`. The name part of the file name. The file is the one the transform made.
    * `async` - makes the versions in tasks. The default is `false`, which makes them one after the other.
    * `timeout` - with `async`, the milliseconds each task has to finish. The task is killed after that. The default is 15000.
    * `spawn` - with `async`, the function that starts a task. It takes the function to run and gives a `Task`. The default is `Task.async/1`. Use it when the task needs the context of your process.
    * `runner` - the `Entrepot.Runner` that runs commands. It is passed to `Entrepot.Transform.apply/4`, with the `timeout` when `async` is set, so a runner that can stop a command ends it at that time.
    * `tool_available?` and `error_lines` - passed to `Entrepot.Transform.apply/4`.

  ## Example

  As plain code:

      {:ok, file} = Entrepot.LocalFile.new("/tmp/upload/abc123.png")

      transform = fn
        :default, _file -> :noaction
        :thumbnail, _file -> {"convert", ["-resize", "100x100"], "jpg"}
      end

      Entrepot.Versions.process([:default, :thumbnail], file, transform: transform)
      # {:ok, %{
      #   default: %{path: "/tmp/upload/abc123.png", filename: "abc123.png"},
      #   thumbnail: %{path: "/tmp/XYZ.jpg", filename: "abc123.jpg"}
      # }}
  """
  @spec process([term()], LocalFile.t(), keyword()) ::
          {:ok, map()} | {:error, [{term(), term()}]}
  def process(versions, %LocalFile{} = file, opts) do
    transform_fun = Keyword.fetch!(opts, :transform)
    run = fn version -> {version, make(version, file, transform_fun, opts)} end

    versions
    |> results(run, opts)
    |> collect(file)
  end

  defp results(versions, run, opts) do
    if opts[:async] do
      spawn_fun = opts[:spawn] || (&Task.async/1)
      tasks = Enum.map(versions, fn version -> spawn_fun.(fn -> run.(version) end) end)

      tasks
      |> Task.yield_many(timeout: opts[:timeout] || @default_timeout, on_timeout: :kill_task)
      |> Enum.zip(versions)
      |> Enum.map(fn
        {{_task, {:ok, result}}, _version} -> result
        {{_task, nil}, version} -> {version, {:error, :timeout}}
        {{_task, {:exit, reason}}, version} -> {version, {:error, {:exit, reason}}}
      end)
    else
      Enum.map(versions, run)
    end
  end

  defp collect(results, file) do
    case Enum.filter(results, &match?({_, {:error, _}}, &1)) do
      [] ->
        {:ok, for({version, {:ok, %{} = made, _temp}} <- results, into: %{}, do: {version, made})}

      errors ->
        remove_temp_files(results, file)
        {:error, Enum.map(errors, fn {version, {:error, reason}} -> {version, reason} end)}
    end
  end

  # never the file the versions are made of, which a `:noaction` version gives as it is
  defp remove_temp_files(results, file) do
    for {_version, {:ok, %{path: path}, true}} <- results, path != file.path, do: File.rm(path)
  end

  defp make(version, file, transform_fun, opts) do
    transform = transform_fun.(version, file)

    case Transform.apply(transform, file, version, transform_opts(opts)) do
      {:ok, nil} ->
        {:ok, nil, false}

      {:ok, %LocalFile{} = made} ->
        name = name(opts[:file_name], version, made)

        {:ok, %{path: made.path, filename: name <> extension(transform, version, made)},
         made.is_tempfile? == true}

      {:ok, other} ->
        {:error, {:invalid_transform_result, other}}

      {:error, _} = error ->
        error
    end
  end

  # the timeout reaches the runner only with `async`, as that is when the version has one
  defp transform_opts(opts) do
    opts
    |> Keyword.take([:tool_available?, :error_lines, :runner])
    |> Keyword.put(:timeout, if(opts[:async], do: opts[:timeout] || @default_timeout))
  end

  defp name(nil, _version, file), do: Path.basename(file.file_name, Path.extname(file.file_name))
  defp name(file_name_fun, version, file), do: file_name_fun.(version, file)

  defp extension(:skip, _version, _file), do: ""
  defp extension({_, _, ext}, _version, _file), do: ".#{ext}"

  defp extension({transform_fun, extension_fun}, version, file)
       when is_function(transform_fun) and is_function(extension_fun),
       do: ".#{extension_fun.(version, file)}"

  defp extension(_, _version, file), do: Path.extname(file.file_name)

  @doc """
  Makes one version of a stored file, given by its `Entrepot.Locator`, and gives the `Entrepot.LocalFile` of it. It does not store it: the caller names it and puts it where it wants.

  A storage with a local path (Disk) is read in place. Others (S3) are downloaded to a temp file first, which is removed once the transform ran. A `:noaction` transform on such a file gives the file as it is, so it is not removed then.

  `transform` is one transform, as in `Entrepot.Transform`.

  ## Results

    * `{:ok, %Entrepot.LocalFile{}}`, or `{:ok, nil}` for a `:skip` transform.
    * `{:error, :not_found}` when the stored file is missing.
    * `{:error, reason}` for any other failure of the storage or of the transform.

  ## Options

    * `version` - the version name given to a function transform. The default is `:default`.
    * `storage_opts` - the options for the storage's `path` and `read`, such as `root_dir` for Disk. The default is `[]`.
    * `runner` and `timeout` - passed to `Entrepot.Transform.apply/4`. No timeout is set by default.
    * `tool_available?` and `error_lines` - passed to `Entrepot.Transform.apply/4`.

  ## Example

  As plain code:

      locator = %Entrepot.Locator{id: "uploads/abc123.png", storage: Entrepot.Storages.Disk}

      Entrepot.Versions.variant(locator, {"convert", ["-resize", "100x100"], "jpg"},
        storage_opts: [root_dir: "priv/uploads"]
      )
      # {:ok, %Entrepot.LocalFile{path: "/tmp/XYZ.jpg", is_tempfile?: true, ...}}
  """
  @spec variant(Entrepot.Locator.t(), Transform.transform(), keyword()) ::
          {:ok, LocalFile.t() | nil} | {:error, term()}
  def variant(%Entrepot.Locator{id: id, storage: storage}, transform, opts \\ []) do
    storage = storage_module(storage)
    storage_opts = opts[:storage_opts] || []
    version = opts[:version] || :default

    with {:ok, file} <- source(storage, id, storage_opts) do
      result =
        Transform.apply(transform, file, version, Keyword.take(opts, [:tool_available?, :error_lines, :runner, :timeout]))
      if file.is_tempfile? == true and not keeps?(result, file), do: File.rm(file.path)
      result
    end
  end

  # the transform gave the downloaded file itself back (`:noaction`)
  defp keeps?({:ok, %LocalFile{path: path}}, %LocalFile{path: path}), do: true
  defp keeps?(_result, _file), do: false

  defp source(storage, id, storage_opts) do
    path = storage.path(id, storage_opts)

    if is_binary(path) and File.exists?(path) do
      LocalFile.new(path)
    else
      with {:ok, contents} <- storage.read(id, storage_opts) do
        temp = LocalFile.temp_path(Path.extname(id))

        with :ok <- File.write(temp, contents),
             do: {:ok, %LocalFile{path: temp, file_name: Path.basename(id), is_tempfile?: true}}
      end
    end
  end

  defp storage_module(storage) when is_atom(storage), do: storage
  defp storage_module(storage) when is_binary(storage), do: Module.safe_concat([storage])
end
