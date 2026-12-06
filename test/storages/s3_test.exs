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
end
