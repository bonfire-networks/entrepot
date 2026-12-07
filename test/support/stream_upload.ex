defmodule Entrepot.StreamUpload do
  @moduledoc """
  A test upload with no path whose `stream/2` gives a function stream (built by `Stream.resource/3`, as a fetcher's body stream is, not a `Stream` struct).

  `raise_after: n` makes the stream raise after `n` chunks. `reads` is a `:counters` ref, added to for each chunk read.
  """
  defstruct chunks: [], name: "streamed", raise_after: nil, reads: nil

  def new(chunks, opts \\ []) do
    struct!(__MODULE__, [chunks: chunks, reads: :counters.new(1, [])] ++ opts)
  end

  def reads(%__MODULE__{reads: reads}), do: :counters.get(reads, 1)

  def source(%__MODULE__{chunks: chunks, raise_after: raise_after, reads: reads}) do
    Stream.resource(
      fn -> chunks end,
      fn
        [] ->
          {:halt, []}

        rest when is_integer(raise_after) and length(chunks) - length(rest) >= raise_after ->
          raise "stream failed"

        [chunk | rest] ->
          :counters.add(reads, 1, 1)
          {[chunk], rest}
      end,
      fn _ -> :ok end
    )
  end

  defimpl Entrepot.Upload do
    def contents(_upload), do: {:error, "contents must not be called for a stream"}

    def path(_upload), do: nil

    def name(upload), do: upload.name

    def stream(upload, _opts), do: {:ok, Entrepot.StreamUpload.source(upload)}
  end
end
