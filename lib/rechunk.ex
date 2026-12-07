defmodule Entrepot.Rechunk do
  @moduledoc """
  Re-chunks a stream of binaries into chunks of at least `size` bytes (the last one may be shorter).

  S3 parts must be at least 5 MiB (but the last), while a body stream gives much smaller chunks.

  It is lazy: it holds `size` bytes plus one source chunk. A source that raises while it is read raises out of the result after the chunks before it, so a halt is never taken for a whole body.
  """

  @spec chunks(Enumerable.t(), pos_integer()) :: Enumerable.t()
  def chunks(stream, size) when is_integer(size) and size > 0 do
    Stream.chunk_while(
      stream,
      {[], 0},
      fn chunk, {acc, count} ->
        count = count + IO.iodata_length(chunk)
        acc = [chunk | acc]

        if count >= size,
          do: {:cont, acc |> Enum.reverse() |> IO.iodata_to_binary(), {[], 0}},
          else: {:cont, {acc, count}}
      end,
      fn
        {[], 0} -> {:cont, {[], 0}}
        {acc, _count} -> {:cont, acc |> Enum.reverse() |> IO.iodata_to_binary(), {[], 0}}
      end
    )
  end
end
