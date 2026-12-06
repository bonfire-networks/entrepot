defmodule Entrepot.NetworkDisabledFetcher do
  # Default test fetcher, so no test reaches the network by accident
  @behaviour Entrepot.Fetcher

  @impl true
  def fetch(_uri, _opts), do: {:error, :network_disabled_in_tests}
end
