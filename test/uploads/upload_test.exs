defmodule Entrepot.Uploads.URI do
  # Changes the app env
  use ExUnit.Case, async: false
  @moduletag :bypass

  setup do
    # Needs the real fetcher against the Bypass server
    Application.put_env(:entrepot, :uri_fetcher, Entrepot.Fetchers.Httpc)

    on_exit(fn ->
      Application.put_env(:entrepot, :uri_fetcher, Entrepot.NetworkDisabledFetcher)
    end)

    %{mock_server: Bypass.open()}
  end

  describe "contents/1 with non 200 response code" do
    setup %{mock_server: mock_server} do
      Bypass.stub(mock_server, "GET", "/file-path", fn conn ->
        Plug.Conn.resp(conn, 422, "some error")
      end)

      %{
        result:
          Entrepot.Upload.contents(URI.parse("http://localhost:#{mock_server.port}/file-path"))
      }
    end

    test "returns error tuple", %{result: result} do
      assert {:error, _} = result
    end
  end
end
