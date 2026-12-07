defmodule Entrepot.UnreadableUpload do
  defstruct name: "hi"

  defimpl Entrepot.Upload do
    def contents(_), do: {:error, "cannot read"}

    def path(_), do: nil

    def stream(_, _opts), do: nil

    def name(upload), do: upload.name
  end
end
