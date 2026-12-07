defimpl Entrepot.Upload, for: File.Stream do
  def path(%{path: path}) when is_binary(path) do
    case File.exists?(path) do
      false -> nil
      true -> path
    end
  end

  def contents(%{} = stream) do
    stream
  end

  def stream(stream, _opts), do: {:ok, stream}

  def name(%{path: path}), do: path
end

defimpl Entrepot.Upload, for: Stream do
  def path(_) do
    nil
  end

  def contents(%{} = stream) do
    stream
  end

  def stream(stream, _opts), do: {:ok, stream}

  def name(_), do: nil
end
