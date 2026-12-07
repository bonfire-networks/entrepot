defprotocol Entrepot.Upload do
  @moduledoc """
  A protocol defining the interface for file uploads.

  This protocol should be implemented by any struct that represents an uploadable file.

  There are built-in implementations for `Plug.Upload`, `File.Stream, `Stream`, `URI` and `Entrepot.Locator`.
  """

  @doc """
  Retrieves the contents of the upload.

  ## Returns

  - `{:ok, iodata()}`: The contents of the upload.
  - `{:error, String.t()}`: An error message if the contents cannot be retrieved.
  """
  @spec contents(struct()) :: {:ok, iodata()} | {:error, String.t()}
  def contents(upload)

  @doc """
  Retrieves the name of the upload.

  ## Returns

  - `String.t()`: The name of the upload.
  """
  @spec name(struct()) :: String.t()
  def name(upload)

  @doc """
  Retrieves the path of the upload, if available.

  ## Returns

  - `String.t()`: The path of the upload.
  - `nil`: If no path is available.
  """
  @spec path(struct()) :: String.t() | nil
  def path(upload)

  @doc """
  Hands out the contents as a stream, for a storage that can write chunk by chunk.

  `opts[:fetch_opts]` goes to the fetcher of a `URI`.

  The stream may raise while it is read (a body that ends incomplete, a refusal partway). A caller must not take a halted stream for a whole body.

  ## Returns

  - `{:ok, Enumerable.t()}`: the contents, to be read once.
  - `{:error, term()}`: the stream could not be opened. The caller must not fall back to `contents/1`.
  - `nil`: this upload has no stream (it has a path, or its fetcher cannot stream), so use `path/1` or `contents/1`.
  """
  @spec stream(struct(), keyword()) :: {:ok, Enumerable.t()} | {:error, term()} | nil
  def stream(upload, opts)
end

defimpl Entrepot.Upload, for: Entrepot.Locator do
  def contents(locator), do: Entrepot.storage!(locator).read(locator.id)

  # Disk's `stream/2` gives `nil` for a missing file. `opts[:source_opts]` are the options of the storage the file is read from (set by `Entrepot.copy/3`)
  def stream(locator, opts) do
    case Entrepot.storage!(locator).stream(locator.id, Keyword.get(opts, :source_opts, [])) do
      nil -> {:error, :not_found}
      stream -> {:ok, stream}
    end
  end

  def name(%{metadata: %{name: name}}), do: name
  def name(%{id: id}), do: id

  def path(%{} = locator), do: Entrepot.storage!(locator).path(locator)
end
