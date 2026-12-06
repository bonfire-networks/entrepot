defmodule Entrepot.LocalFile do
  @moduledoc """
  A file on the local disk that a `Entrepot.Transform` reads, and may replace with a new one. It is an optional building block: nothing here runs unless you call it.

  ## Fields

    * `path` - where the file is.
    * `file_name` - its name. This is not always the name in `path`: an upload keeps the name the client gave it.
    * `is_tempfile?` - true for a file that a transform made. The caller removes it once done with it.

  A function transform can match on these, for example `%{file_name: _, path: _}`.

  ## Example

  As plain code:

      {:ok, file} = Entrepot.LocalFile.new("/tmp/upload/photo.png")
      # %Entrepot.LocalFile{path: "/tmp/upload/photo.png", file_name: "photo.png", is_tempfile?: nil}

      Entrepot.LocalFile.temp_path("webp")
      # "/tmp/ABCDEFGHIJKLMNOPQRSTUVWXYZ234567.webp"
  """

  defstruct [:path, :file_name, :is_tempfile?]

  @type t :: %__MODULE__{
          path: binary() | nil,
          file_name: binary() | nil,
          is_tempfile?: boolean() | nil
        }

  @doc """
  Builds a file from a local path, or from a map with `path` and `filename` (as `Plug.Upload` has). Gives `{:error, :invalid_file_path}` if nothing is at the path.
  """
  @spec new(binary() | %{path: binary(), filename: binary()}) ::
          {:ok, t()} | {:error, :invalid_file_path}
  def new(path) when is_binary(path), do: build(path, Path.basename(path))
  def new(%{path: path, filename: filename}) when is_binary(path), do: build(path, filename)
  def new(_), do: {:error, :invalid_file_path}

  defp build(path, file_name) do
    if File.exists?(path),
      do: {:ok, %__MODULE__{path: path, file_name: file_name}},
      else: {:error, :invalid_file_path}
  end

  @doc """
  A new path in the temp dir, for a file to be written to. It ends in the given extension (with or without its dot), or the extension of the given file's path, or has none.

  The `tmp_dir` option sets the directory, which is the system's temp dir by default.
  """
  @spec temp_path(nil | t() | atom() | binary(), keyword()) :: binary()
  def temp_path(item \\ nil, opts \\ [])

  def temp_path(%__MODULE__{path: path}, opts), do: temp_path(Path.extname(path || ""), opts)

  def temp_path(extension, opts) do
    extension = to_string(extension)

    suffix =
      cond do
        extension == "" -> ""
        String.starts_with?(extension, ".") -> extension
        true -> "." <> extension
      end

    name = :crypto.strong_rand_bytes(20) |> Base.encode32()

    Path.join(opts[:tmp_dir] || System.tmp_dir(), name <> suffix)
  end
end
