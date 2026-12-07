defmodule Entrepot.RechunkTest do
  use ExUnit.Case, async: true

  alias Entrepot.Rechunk

  test "every chunk but the last has at least `size` bytes, and the bytes are kept" do
    input = for i <- 1..1_000, do: String.duplicate(<<rem(i, 256)>>, 100)

    chunks = input |> Rechunk.chunks(4_096) |> Enum.map(&IO.iodata_to_binary/1)

    {last, init} = List.pop_at(chunks, -1)

    assert Enum.all?(init, &(byte_size(&1) >= 4_096))
    assert byte_size(last) > 0
    assert Enum.join(chunks) == Enum.join(input)
  end

  test "an empty stream gives no chunks" do
    assert [] == [] |> Rechunk.chunks(10) |> Enum.to_list()
  end

  test "one chunk shorter than `size` gives that one chunk" do
    assert ["abc"] == ["abc"] |> Rechunk.chunks(10) |> Enum.map(&IO.iodata_to_binary/1)
  end

  test "a source that raises midway raises when read, after the chunks before it" do
    source =
      Stream.resource(
        fn -> 0 end,
        fn
          3 -> raise "boom"
          n -> {[String.duplicate("x", 10)], n + 1}
        end,
        fn _ -> :ok end
      )

    {:ok, agent} = Agent.start_link(fn -> [] end)

    assert_raise RuntimeError, "boom", fn ->
      source
      |> Rechunk.chunks(10)
      |> Enum.each(fn chunk -> Agent.update(agent, &[IO.iodata_to_binary(chunk) | &1]) end)
    end

    assert Agent.get(agent, & &1) |> Enum.reverse() == List.duplicate(String.duplicate("x", 10), 3)
  end

  test "it is lazy: the first chunk of an endless source reads no more than `size` plus one source chunk" do
    counter = :counters.new(1, [])

    source =
      Stream.repeatedly(fn ->
        :counters.add(counter, 1, 1)
        String.duplicate("y", 100)
      end)

    assert [first] = source |> Rechunk.chunks(1_000) |> Enum.take(1)
    assert IO.iodata_length(first) >= 1_000
    # 10 source chunks reach 1,000 bytes, and at most one more may be read
    assert :counters.get(counter, 1) <= 11
  end
end
