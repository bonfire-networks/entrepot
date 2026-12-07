defmodule Entrepot do
  @moduledoc "./README.md" |> File.stream!() |> Enum.drop(1) |> Enum.join()

  # This module provides cross-location functionality, such as copying files between storages.

  alias Entrepot.Locator
  alias Entrepot.Errors.InvalidStorage
  alias Entrepot.Storages.S3

  @doc """
  Copies a file from one storage to another.

  ## Parameters

  - `locator`: A `Locator` struct representing the file to be copied.
  - `dest_storage`: The destination storage module.
  - `opts`: Optional keyword list of options to be passed to the storage modules. They go to both the source and the destination. `source:` is a keyword list merged over them for the source side only (eg. another bucket or other credentials for an S3 source).

  The file is stored under the same id (`prefix:` and `name:` are set from it). The source's metadata is kept, plus `copied_from`.

  Between two S3 locations with the same endpoint and credentials (`Entrepot.Storages.S3.clonable?/2`) the copy is made by S3 itself (`S3.clone/3`), with no download. Otherwise the file is streamed through this server, one chunk at a time.

  ## Returns

  - `{:ok, Locator.t()}`: A new `Locator` struct for the copied file.
  - `{:error, term()}`: An error tuple if the copy operation fails, including `{:error, :not_found}` for a missing source.

  ## Raises

  - Raises an error if attempting to copy a file to the same storage (other than S3, which can copy between buckets).

  ## Examples

      Entrepot.copy(%Locator{id: "file.txt", storage: Disk}, S3)
      #=> {:ok,%Locator{id: "file.txt", storage: S3, metadata: %{copied_from: Disk}}}
  """
  def copy(locator, dest_storage, opts \\ [])

  def copy(%Locator{} = locator, dest_storage, opts) do
    source_storage = storage!(locator)
    {source_config, opts} = Keyword.pop(opts, :source, [])
    source_opts = Keyword.merge(opts, source_config)

    cond do
      source_storage == dest_storage and source_storage == S3 and
          S3.clonable?(source_opts, opts) ->
        locator
        |> clone_on_s3(source_opts, opts)
        |> copied(locator, source_storage, dest_storage)

      source_storage == dest_storage and source_storage != S3 ->
        raise "Use `#{inspect(source_storage)}.clone/3` when you want to clone a file on the same storage"

      true ->
        locator
        |> stream_copy(source_storage, dest_storage, source_opts, opts)
        |> copied(locator, source_storage, dest_storage)
    end
  end

  # TODO: replaced by the clauses above, which also copy between two S3 buckets and keep the metadata. The old version called `source_storage.clone / 3` (a call of `clone/0`, so the message never came out), passed the same options to both sides, and gave the file no prefix.
  # def copy(%Locator{storage: source_storage}, dest_storage, _opts)
  #     when source_storage == dest_storage do
  #   raise "Use `#{source_storage.clone / 3}` when you want to clone a file on the same storage"
  # end

  # a server-side copy, from the source's bucket to the destination's
  defp clone_on_s3(%Locator{id: id}, source_opts, opts) do
    S3.clone(id, id, Keyword.put(opts, :source_bucket, source_opts[:bucket]))
  end

  # the locator itself is the upload: its `Upload` impl gives a path (Disk) or a stream (S3, RAM) of the source, which the destination writes chunk by chunk
  defp stream_copy(%Locator{id: id} = locator, source_storage, dest_storage, source_opts, opts) do
    with :ok <- source_exists(source_storage, id, source_opts) do
      prefix = if (dir = Path.dirname(id)) == ".", do: "", else: dir

      dest_storage.put(
        locator,
        opts
        |> Keyword.put(:source_opts, source_opts)
        |> Keyword.put(:prefix, prefix)
        |> Keyword.put(:name, Path.basename(id))
      )
    end
  rescue
    exception -> {:error, exception}
  end

  defp source_exists(storage, id, opts) do
    if storage.exists?(id, opts), do: :ok, else: {:error, :not_found}
  end

  defp copied({:ok, id}, %Locator{metadata: metadata}, source_storage, dest_storage) do
    Entrepot.add_metadata(
      Locator.new!(id: id, storage: dest_storage, metadata: metadata || %{}),
      %{copied_from: source_storage}
    )
  end

  defp copied(error_tuple, _locator, _source_storage, _dest_storage), do: error_tuple

  @doc """
  Adds metadata to a Locator.

  ## Parameters

  - `locator`: A `Locator` struct to which metadata will be added.
  - `key`: A key for the metadata (when adding a single key-value pair).
  - `val`: A value for the metadata (when adding a single key-value pair).
  - `data`: A map or keyword list of metadata to be added.

  ## Returns

  - `{:ok, Locator.t()}`: An updated `Locator` struct with the new metadata.
  - `{:error, term()}`: The original error tuple if given an error tuple.

  ## Examples

      Entrepot.add_metadata(%Locator{}, :key, "value")
      #=> {:ok, %Locator{metadata: %{key: "value"}}}

      Entrepot.add_metadata(%Locator{key: "value"}, %{key2: "value2"})
      #=> {:ok,%Locator{metadata: %{key: "value1", key2: "value2"}}}
  """
  def add_metadata(%Locator{} = locator, key, val),
    do: add_metadata(locator, %{key => val})

  def add_metadata(%Locator{} = locator, data) when is_list(data),
    do: add_metadata(locator, Enum.into(data, %{}))

  def add_metadata(%Locator{} = locator, data) when is_map(data),
    do: {:ok, %{locator | metadata: locator.metadata |> Map.merge(data)}}

  def add_metadata(_locator, {:error, e}), do: {:error, e}

  @doc """
  Resolves the storage module from a Locator.

  ## Parameters

  - `locator`: A `Locator` struct containing the storage information.

  ## Returns

  - The resolved storage module as an atom.

  ## Raises

  - `InvalidStorage`: If the storage module cannot be resolved.

  ## Examples

      Entrepot.storage!(%Locator{storage: Disk})
      #=> Disk

      Entrepot.storage!(%Locator{storage: "Elixir.Disk"})
      #=> Disk
  """
  def storage!(%Locator{storage: module_name}) when is_binary(module_name) do
    module_name
    |> String.replace_prefix("", "Elixir.")
    |> String.replace_prefix("Elixir.Elixir", "Elixir")
    |> String.to_existing_atom()
  rescue
    ArgumentError -> raise InvalidStorage
  end

  def storage!(%Locator{storage: module_name}) when is_atom(module_name), do: module_name
end
