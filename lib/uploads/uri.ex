defimpl Entrepot.Upload, for: URI do
  # The fetch is replaced with `config :entrepot, :uri_fetcher, Module` (an `Entrepot.Fetcher`) or the older `{Module, :function}` pair, where the function takes the `%URI{}`.
  def contents(name) do
    case Application.get_env(:entrepot, :uri_fetcher) do
      {mod, fun} -> apply(mod, fun, [name])
      mod when is_atom(mod) and not is_nil(mod) -> mod.fetch(name, [])
      _ -> Entrepot.Fetchers.Httpc.fetch(name, [])
    end
  end

  def path(_) do
    nil
  end

  def name(%{path: path}), do: Path.basename(path)
end
