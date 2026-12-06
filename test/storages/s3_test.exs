defmodule Entrepot.Storages.S3Test do
  use ExUnit.Case

  import Mox

  alias Entrepot.Storages.S3
  alias Entrepot.{MockUpload, UnreadableUpload, ExAwsMock}

  describe "put/1" do
    test "returns success tuple" do
      stub(ExAwsMock, :request, fn _, _ -> {:ok, nil} end)

      assert {:ok, "/hi"} = S3.put(%MockUpload{})
    end

    test "returns error when upload can't be read" do
      stub(ExAwsMock, :request, fn _, _ -> flunk("request must not be made") end)

      assert {:error, _} = S3.put(%UnreadableUpload{}, upload_with: :contents)
    end

    test "returns error when request fails" do
      stub(ExAwsMock, :request, fn _, _ -> {:error, nil} end)

      assert {:error, _} = S3.put(%MockUpload{})
    end
  end

  describe "put/2 with a name" do
    test "stores the upload under that name, as Disk does" do
      test_pid = self()

      stub(ExAwsMock, :request, fn %{path: path}, _ ->
        send(test_pid, {:key, path})
        {:ok, nil}
      end)

      assert {:ok, "some/prefix/other.png"} =
               S3.put(%MockUpload{}, prefix: "some/prefix", name: "other.png", upload_with: :contents)

      assert_received {:key, "some/prefix/other.png"}
    end
  end

  describe "put/2 with bucket override" do
    test "makes request with override value" do
      stub(ExAwsMock, :request, fn %{bucket: "other"}, _ -> {:ok, nil} end)

      assert {:ok, _} = S3.put(%MockUpload{}, bucket: "other")
    end
  end

  describe "put/2 with valid s3 option" do
    test "adds corresponding AWS header to request" do
      stub(ExAwsMock, :request, fn %{headers: %{"x-amz-acl" => "public-read"}}, _ ->
        {:ok, nil}
      end)

      assert {:ok, _} =
               S3.put(%MockUpload{}, s3_options: [acl: "public-read"], upload_with: :contents)
    end
  end

  describe "put/2 with invalid s3 option" do
    test "is noop" do
      stub(ExAwsMock, :request, fn %{headers: %{}}, _ -> {:ok, nil} end)

      assert {:ok, _} = S3.put(%MockUpload{}, s3_options: [bad: "option"], upload_with: :contents)
    end
  end

  describe "read/1" do
    test "returns success tuple with data" do
      stub(ExAwsMock, :request, fn _, _ -> {:ok, %{body: "data"}} end)

      assert {:ok, "data"} = S3.read("fake")
    end

    test "returns :not_found on a 404" do
      stub(ExAwsMock, :request, fn _, _ ->
        {:error, {:http_error, 404, %{body: "", headers: []}}}
      end)

      assert {:error, :not_found} = S3.read("fake")
    end

    test "returns other errors as they are" do
      error = {:error, {:http_error, 500, %{body: "boom"}}}
      stub(ExAwsMock, :request, fn _, _ -> error end)

      assert ^error = S3.read("fake")
    end
  end

  describe "stream/2" do
    test "passes download options on to the operation" do
      stub(ExAwsMock, :stream!, fn %{opts: opts} -> [opts] end)

      assert [[chunk_size: 1, max_concurrency: 1]] =
               "fake" |> S3.stream(chunk_size: 1, max_concurrency: 1) |> Enum.to_list()
    end
  end

  describe "read/2 with bucket override" do
    test "makes request with override value" do
      stub(ExAwsMock, :request, fn %{bucket: "other"}, _ -> {:ok, %{body: ""}} end)

      assert {:ok, _} = S3.read("fake", bucket: "other")
    end
  end

  describe "clone/1" do
    test "returns success tuple" do
      stub(ExAwsMock, :request, fn _, _ -> {:ok, nil} end)

      assert {:ok, "new_path"} = S3.clone("/path", "new_path")
    end
  end

  describe "clone/2 with bucket override" do
    test "makes request with override value" do
      stub(ExAwsMock, :request, fn %{bucket: "other"}, _ -> {:ok, nil} end)

      assert {:ok, _} = S3.clone("fake", "new_path", bucket: "other")
    end
  end

  describe "exists?/2" do
    test "is true on a 200, asking for the headers only" do
      test_pid = self()

      stub(ExAwsMock, :request, fn %{http_method: method, path: path}, _ ->
        send(test_pid, {:request, method, path})
        {:ok, %{status_code: 200, headers: []}}
      end)

      assert S3.exists?("some/key")
      assert_received {:request, :head, "some/key"}
    end

    test "is false on a 404" do
      stub(ExAwsMock, :request, fn _, _ -> {:error, {:http_error, 404, %{body: "", headers: []}}} end)

      refute S3.exists?("some/key")
    end

    test "raises on any other error, not false" do
      stub(ExAwsMock, :request, fn _, _ -> {:error, {:http_error, 403, %{body: "denied"}}} end)

      assert_raise RuntimeError, ~r/denied/, fn -> S3.exists?("some/key") end
    end
  end

  describe "list/2" do
    defp page(keys, token) do
      {:ok,
       %{
         body: %{
           contents: Enum.map(keys, &%{key: &1}),
           is_truncated: if(token, do: "true", else: "false"),
           next_continuation_token: token || ""
         }
       }}
    end

    test "follows the continuation token and returns the keys of every page" do
      test_pid = self()

      stub(ExAwsMock, :request, fn %{params: params}, _ ->
        send(test_pid, {:list, params})

        case params["continuation-token"] do
          nil -> page(["p/a", "p/b"], "tok")
          "tok" -> page(["p/c"], nil)
        end
      end)

      assert {:ok, ["p/a", "p/b", "p/c"]} = S3.list("p/")
      assert_received {:list, %{"prefix" => "p/"} = first}
      refute Map.has_key?(first, "continuation-token")
      assert_received {:list, %{"continuation-token" => "tok"}}
    end

    test "makes no second request once the stop condition is met" do
      test_pid = self()

      stub(ExAwsMock, :request, fn %{params: params}, _ ->
        send(test_pid, {:list, params})
        page(["p/a", "p/b"], "tok")
      end)

      assert {:ok, ["p/a", "p/b"]} = S3.list("p/", until: fn ids -> "p/a" in ids end)
      assert_received {:list, _}
      refute_received {:list, _}
    end

    test "returns an error term, not an empty list" do
      error = {:error, {:http_error, 500, %{body: "boom"}}}
      stub(ExAwsMock, :request, fn _, _ -> error end)

      assert ^error = S3.list("p/")
    end

    test "returns the error of a later page, not the keys of the first" do
      error = {:error, {:http_error, 500, %{body: "boom"}}}

      stub(ExAwsMock, :request, fn %{params: params}, _ ->
        if params["continuation-token"], do: error, else: page(["p/a"], "tok")
      end)

      assert ^error = S3.list("p/")
    end
  end
end
