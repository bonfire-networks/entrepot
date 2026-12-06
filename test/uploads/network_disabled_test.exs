defmodule Entrepot.Uploads.NetworkDisabledTest do
  # Reads the app env that other tests change
  use ExUnit.Case, async: false

  test "a URI with no fetcher override gets the stub's error, not a network call" do
    assert {:error, :network_disabled_in_tests} =
             Entrepot.Upload.contents(URI.parse("http://example.invalid/x"))
  end
end
