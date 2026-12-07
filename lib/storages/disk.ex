defmodule Entrepot.Storages.Disk do
  alias Entrepot.{Storage, Upload}

  @behaviour Storage

  @impl Storage
  def put(upload, opts \\ []) do
    with path <- Path.join(opts[:prefix] || "/", opts[:name] || Upload.name(upload)),
         destination <- path(path, opts) || {:error, "File does not exist at #{path}"},
         true <-
           !File.exists?(destination) || opts[:force] ||
             if(opts[:skip_existing], do: {:ok, destination}) ||
             {:error, "File already exists at #{destination}"},
         :ok <- do_put(opts[:upload_with], upload, destination, opts) do
      {:ok, path}
    end
    |> case do
      {:ok, path} -> {:ok, path}
      # an exception (from a stream that failed) or another term that is not text comes back as is
      {:error, error} when is_binary(error) or is_atom(error) ->
        {:error, "Could not store file: #{error}"}

      {:error, error} ->
        {:error, error}

      other -> {:error, "Could not store file: #{inspect(other)}"}
    end
  end

  defp do_put(_stream, %struct{} = upload, destination, _opts)
       when struct in [File.Stream, Stream, IO.Stream] do
    create_path!(destination)

    upload
    |> Stream.into(File.stream!(destination))
    |> Stream.run()
  end

  defp do_put(:contents, upload, destination, _opts) do
    with {:ok, contents} <- Upload.contents(upload) do
      create_path!(destination)

      File.write(destination, contents)
    end
  end

  defp do_put(_path, upload, destination, opts) do
    path = Upload.path(upload)

    with true <- is_binary(path) and File.exists?(path) do
      create_path!(destination)

      if path == destination do
        do_put(:contents, upload, destination, opts)
      else
        with {:ok, _} <- File.copy(path, destination) do
          :ok
        end
      end
    else
      _false ->
        # no path: write a stream chunk by chunk if the upload has one, else its contents
        case Upload.stream(upload, opts) do
          {:ok, stream} -> write_stream(stream, destination)
          {:error, _} = error -> error
          nil -> do_put(:contents, upload, destination, opts)
        end
    end
  end

  # written to a sibling file and renamed when whole, so a stream that raises leaves nothing at the destination (and an existing file under `force:` stays)
  defp write_stream(stream, destination) do
    create_path!(destination)
    partial = "#{destination}.part-#{System.unique_integer([:positive])}"
    file = File.open!(partial, [:write, :raw, :binary])

    try do
      Enum.each(stream, fn chunk -> :ok = :file.write(file, chunk) end)
      File.close(file)
      File.rename(partial, destination)
    rescue
      exception ->
        File.close(file)
        File.rm(partial)
        {:error, exception}
    end
  end

  def clone(id, dest_path, opts \\ []) do
    path(dest_path, opts)
    |> create_path!

    path(id, opts)
    |> File.cp(path(dest_path, opts))
    |> case do
      :ok -> {:ok, dest_path}
      error_tuple -> error_tuple
    end
  end

  @impl Storage
  def delete(id, opts \\ []) when is_binary(id) do
    path(id, opts)
    |> File.rm()
    |> case do
      :ok -> :ok
      {:error, error} -> {:error, "Could not remove file: #{error}"}
    end
  end

  @impl Storage
  def exists?(id, opts \\ []) when is_binary(id), do: id |> path(opts) |> File.regular?()

  # a prefix is a directory, listed at any depth. Ids come back as `put` returns them: without the `root_dir`
  @impl Storage
  def list(prefix, opts \\ []) when is_binary(prefix) do
    dir = path(prefix, opts)

    ids =
      Path.join(dir, "**/*")
      |> Path.wildcard()
      |> Enum.filter(&File.regular?/1)
      |> Enum.map(&strip_root(&1, opts))

    {:ok, ids}
  end

  defp strip_root(full_path, opts) do
    case config(opts) |> Keyword.get(:root_dir) do
      nil -> full_path
      root_dir -> Path.relative_to(full_path, root_dir)
    end
  end

  @impl Storage
  def stream(path, opts \\ []) do
    path = path(path, opts)
    if File.exists?(path),
      do: File.stream!(path, opts[:stream_opts] || [], opts[:chunk_size] || 512)
  end

  @impl Storage
  def read(path, opts \\ []) do
    case path(path, opts) |> File.read() do
      {:error, :enoent} -> {:error, :not_found}
      result -> result
    end
  end

  @impl Storage
  def url(path, opts \\ []), do: Path.join("/", path(path, opts))

  @impl Storage
  def path(path, opts \\ [])

  def path(path, opts) when is_binary(path) do
    opts = config(opts)
    root_dir = Keyword.get(opts, :root_dir)

    if is_nil(root_dir) or String.starts_with?(path, Path.join("/", root_dir)) do
      String.trim(path, "/")
    else
      Path.join(root_dir, path)
    end
  end

  def path(%{} = upload, opts) do
    Upload.name(upload)
    |> path(opts)
  end

  defp config(opts) do
    Application.get_env(:entrepot, __MODULE__, [])
    |> Keyword.merge(opts)
  end

  # defp config(opts, key) do
  #   config(opts)
  #   |> Keyword.fetch!(key)
  # end

  defp create_path!(path) do
    path |> Path.dirname() |> File.mkdir_p!()
  end
end
