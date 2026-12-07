defmodule Entrepot.Storages.S3 do
  alias Entrepot.{Storage, Upload}

  @behaviour Storage

  alias ExAws.S3, as: Client

  # S3's minimum size of a part but the last
  @default_part_size 5 * 1024 * 1024

  @impl Storage
  def put(upload, opts \\ []) do
    # `name:` is the stored name, as for Disk, else the upload's own
    key = Path.join(opts[:prefix] || "/", opts[:name] || Upload.name(upload))

    case do_put(opts[:upload_with], upload, key, opts) do
      {:ok, _} -> {:ok, key}
      error -> handle_error(error)
    end
  end

  def clone(source_id, dest_path, opts \\ []) do
    opts = config(opts)
    default_bucket = Keyword.get(opts, :bucket)

    case Client.put_object_copy(
           Keyword.get(opts, :dest_bucket) || default_bucket,
           dest_path,
           Keyword.get(opts, :source_bucket) || default_bucket,
           source_id
         )
         |> ex_aws_module().request(opts) do
      {:ok, _} -> {:ok, dest_path}
      error -> handle_error(error)
    end
  end

  @impl Storage
  def delete(id, opts \\ []) do
    case Client.delete_object(config(opts, :bucket), id)
         |> ex_aws_module().request(opts) do
      {:ok, _} -> :ok
      error -> handle_error(error)
    end
  end

  @impl Storage
  def exists?(id, opts \\ []) do
    case Client.head_object(config(opts, :bucket), id) |> ex_aws_module().request(opts) do
      {:ok, _} -> true
      {:error, {:http_error, 404, _}} -> false
      # a tuple would be truthy, so an error raises
      {:error, error} -> raise "Could not check #{id} on S3: #{inspect(error)}"
    end
  end

  # one request per 1,000 keys, following the continuation token until the listing ends or `opts[:until]` says the caller has what it wants
  @impl Storage
  def list(prefix, opts \\ []) when is_binary(prefix), do: do_list(prefix, opts, nil, [])

  defp do_list(prefix, opts, token, acc) do
    request_opts = [prefix: prefix] ++ if(token, do: [continuation_token: token], else: [])

    case Client.list_objects_v2(config(opts, :bucket), request_opts)
         |> ex_aws_module().request(opts) do
      {:ok, %{body: body}} ->
        acc = acc ++ Enum.map(body.contents, & &1.key)
        next = body[:next_continuation_token]

        if body[:is_truncated] in [true, "true"] and is_binary(next) and next != "" and
             not stop_listing?(opts[:until], acc),
           do: do_list(prefix, opts, next, acc),
           else: {:ok, acc}

      error ->
        handle_error(error)
    end
  end

  defp stop_listing?(nil, _ids), do: false
  defp stop_listing?(until, ids), do: until.(ids) == true

  @impl Storage
  def stream(id, opts \\ []) do
    Client.download_file(config(opts, :bucket), id, :memory, opts)
    # the options are also the per-call config, so a source can have other credentials than the app's
    |> ex_aws_module().stream!(opts)
  end

  @doc """
  Whether two sets of options point to the same endpoint with the same credentials, so that S3 itself can copy a file from one bucket to the other (`clone/3`). If not, the file has to be read and written through this server.

  Each argument is merged over the app's S3 config first.
  """
  def clonable?(source_opts, dest_opts) do
    source = config(source_opts)
    dest = config(dest_opts)

    Enum.all?(
      [:host, :scheme, :port, :region, :access_key_id, :secret_access_key, :security_token],
      &(Keyword.get(source, &1) == Keyword.get(dest, &1))
    )
  end

  @impl Storage
  def read(id, opts \\ []) do
    case Client.get_object(config(opts, :bucket), id) |> ex_aws_module().request(opts) do
      {:ok, %{body: contents}} -> {:ok, contents}
      {:error, {:http_error, 404, _}} -> {:error, :not_found}
      error -> handle_error(error)
    end
  end

  @impl Storage
  def url(path, opts \\ []) do
    opts = prepare_url_opts(opts)
    # |> IO.inspect(label: "S3 URL opts")

    if Keyword.get(opts, :unsigned) do
      unsigned_url(path, opts)
    else
      signed_url(path, opts)
    end
  end

  defp signed_url(path, opts) do
    opts = opts
    |> Keyword.put_new(:expires_in, 7200) # set a default just in case none is configured

    case ExAws.Config.new(:s3, opts)
        |> Client.presigned_url(:get, Keyword.fetch!(opts, :bucket), path, opts) do
      {:ok, url} -> 
        {:ok, url}
      error -> handle_error(error)
    end
  end

  defp unsigned_url(path, opts) do
    {:ok, prepare_unsigned_url(
      Keyword.fetch!(opts, :bucket), 
      path, 
      ExAws.Config.new(:s3, opts), 
      Keyword.get(opts, :virtual_host, false), 
      Keyword.get(opts, :bucket_as_host, false)
    )}
  end

  @impl Storage
  def path(_path, _opts \\ []), do: nil

  defp do_put(:contents, upload, key, opts) do
    with {:ok, contents} <- Upload.contents(upload) do
      opts = config(opts)
      s3_opts = prepare_s3_options(upload, opts)
      
      Client.put_object(
        config(opts, :bucket),
        key,
        contents,
        s3_opts
      )
      |> ex_aws_module().request(opts)
    end
  end

  defp do_put(_stream, upload, key, opts) do
    with path when is_binary(path) <- Upload.path(upload) do
      opts = config(opts)
      s3_opts = prepare_s3_options(upload, opts)
      
      path
      |> Client.Upload.stream_file()
      |> Client.upload(
        config(opts, :bucket),
        key,
        s3_opts
      )
      |> ex_aws_module().request(opts)
    else
      nil ->
        # no path: send a stream part by part if the upload has one, else its contents
        case Upload.stream(upload, opts) do
          {:ok, stream} -> put_stream(stream, upload, key, opts)
          {:error, _} = error -> error
          nil -> do_put(:contents, upload, key, opts)
        end
    end
  end

  # ExAws makes one part per source element, so the stream is re-chunked into parts of `part_size` (S3's minimum is 5 MiB). ExAws reads the source in the calling process, so a raise comes out of `request/2` and is given back as the error. An upload cut off this way leaves its multipart upload open until a bucket lifecycle rule aborts it.
  defp put_stream(stream, upload, key, opts) do
    opts = config(opts)
    s3_opts = prepare_s3_options(upload, opts)

    stream
    |> Entrepot.Rechunk.chunks(Keyword.get(opts, :part_size, @default_part_size))
    |> Client.upload(config(opts, :bucket), key, s3_opts)
    |> ex_aws_module().request(opts)
  rescue
    exception -> {:error, exception}
  end

  defp prepare_s3_options(_upload, opts) do
    Keyword.get(opts, :s3_options, opts)
    |> Keyword.put(:content_type, opts[:content_type])
    # |> IO.inspect(label: "S3 options")
  end

  defp config(opts) do
    Application.get_env(:entrepot, __MODULE__, [])
    |> Keyword.merge(opts)
  end

  defp config(opts, key) do
    config(opts)
    |> Keyword.fetch!(key)
  end

  defp ex_aws_module() do
    Application.get_env(:entrepot, __MODULE__, [])
    |> Keyword.get(:ex_aws_module, ExAws)
  end

  defp handle_error({:error, error}) do
    {:error, error}
  end

  defp prepare_url_opts(opts) do
    opts = config(opts)
    
    # Add CDN support - check if asset_host is configured
    if Keyword.get(opts, :bucket_as_host) do
      opts
        |> Keyword.put(:bucket_as_host, true)
        |> Keyword.put(:virtual_host, true)
    else
        opts
    end
  end

  defp prepare_unsigned_url(bucket, object, config, virtual_host, bucket_as_host) do
    port = sanitized_port_component(config)

    object =
      if object do
        ensure_slash(object)
      else
        ""
      end

    case virtual_host do
      true ->
        case bucket_as_host do
          true -> "#{config[:scheme]}#{bucket}#{port}#{object}"
          false -> "#{config[:scheme]}#{bucket}.#{config[:host]}#{port}#{object}"
        end

      false ->
        "#{config[:scheme]}#{config[:host]}#{port}/#{bucket}#{object}"
    end
  end

  # If we're using a standard port such as 80 or 443, ignore it
  @excluded_ports [80, "80", 443, "443"]
  defp sanitized_port_component(%{port: nil}), do: ""
  defp sanitized_port_component(%{port: port}) when port in @excluded_ports, do: ""
  defp sanitized_port_component(%{port: port}), do: ":#{port}"
  defp sanitized_port_component(_), do: ""

  defp ensure_slash("/" <> _ = path), do: path
  defp ensure_slash(path), do: "/" <> path

  # TODO: unused, nothing turns on S3 transfer acceleration
  # defp put_accelerate_host(config) do
  #   Map.put(config, :host, "s3-accelerate.amazonaws.com")
  # end



end
