defimpl Entrepot.Upload, for: URI do
  # The fetch is replaced with `config :entrepot, :uri_fetcher, Module` (an `Entrepot.Fetcher`) or the older `{Module, :function}` pair, where the function takes the `%URI{}`.
  def contents(name) do
    case Application.get_env(:entrepot, :uri_fetcher) do
      {mod, fun} -> apply(mod, fun, [name])
      mod when is_atom(mod) and not is_nil(mod) -> mod.fetch(name, [])
      _ -> Entrepot.Fetchers.Httpc.fetch(name, [])
    end
  end

  # `nil` when the fetcher has no `fetch_stream/2` (or is a `{module, function}` pair), so the caller uses `contents/1`. An error from `fetch_stream/2` comes back as is: it is never retried as a whole-body fetch.
  def stream(name, opts) do
    case Application.get_env(:entrepot, :uri_fetcher) do
      mod when is_atom(mod) and not is_nil(mod) ->
        stream_with(mod, name, opts)

      {_mod, _fun} ->
        nil

      _ ->
        stream_with(Entrepot.Fetchers.Httpc, name, opts)
    end
  end

  defp stream_with(mod, name, opts) do
    if Code.ensure_loaded?(mod) and function_exported?(mod, :fetch_stream, 2),
      do: mod.fetch_stream(name, opts[:fetch_opts] || [])
  end

  def path(_) do
    nil
  end

  def name(%{path: path}), do: Path.basename(path)
end
