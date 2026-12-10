defmodule NeuZeitWeb.RateLimit do
  @moduledoc """
  Fixed-window per-IP rate limiter backed by ETS.

  Uses `X-Forwarded-For` only when the peer IP belongs to a trusted proxy,
  taking the rightmost untrusted address so a spoofed header cannot bypass
  the limit. IPv4-mapped IPv6 addresses from dual-stack sockets are normalized
  to IPv4 tuples before matching.
  """

  use Gettext, backend: NeuZeitWeb.Gettext

  import Bitwise
  import Plug.Conn

  @behaviour Plug

  @table :neu_zeit_rate_limit
  @sweep_interval_ms :timer.minutes(1)

  # Loopback and local/Docker bridge subnets. In production, the application
  # binds to 127.0.0.1 and sits behind Caddy on the host or local network.
  @default_trusted_proxies [
    {{127, 0, 0, 0}, 8},
    {{0, 0, 0, 0, 0, 0, 0, 1}, 128},
    {{10, 0, 0, 0}, 8},
    {{172, 16, 0, 0}, 12},
    {{192, 168, 0, 0}, 16},
    {{0xFC00, 0, 0, 0, 0, 0, 0, 0}, 7}
  ]

  defmodule Store do
    @moduledoc false
    use GenServer

    def start_link(opts \\ []) do
      name = Keyword.get(opts, :name, __MODULE__)
      GenServer.start_link(__MODULE__, opts, name: name)
    end

    @impl GenServer
    def init(opts) do
      table = Keyword.fetch!(opts, :table)
      interval = Keyword.fetch!(opts, :sweep_interval_ms)
      NeuZeitWeb.RateLimit.ensure_table(table)
      Process.send_after(self(), :sweep, interval)
      {:ok, %{table: table, interval: interval}}
    end

    @impl GenServer
    def handle_info(:sweep, %{table: table, interval: interval} = state) do
      NeuZeitWeb.RateLimit.sweep(table, System.system_time(:second))
      Process.send_after(self(), :sweep, interval)
      {:noreply, state}
    end
  end

  def child_spec(opts \\ []) do
    store_opts =
      opts
      |> Keyword.put_new(:table, @table)
      |> Keyword.put_new(:sweep_interval_ms, @sweep_interval_ms)

    %{
      id: __MODULE__,
      start: {Store, :start_link, [store_opts]}
    }
  end

  @doc false
  def ensure_table(table \\ @table) do
    if :ets.whereis(table) == :undefined do
      :ets.new(table, [
        :set,
        :public,
        :named_table,
        read_concurrency: true,
        write_concurrency: true
      ])
    end

    table
  end

  @doc false
  def sweep(table \\ @table, now \\ System.system_time(:second)) do
    match_spec = [{{:_, :_, :"$1"}, [{:"=<", :"$1", now}], [true]}]
    :ets.select_delete(table, match_spec)
  end

  ## Plug

  @impl Plug
  def init(opts) do
    bucket = Keyword.fetch!(opts, :bucket)
    limit = Keyword.fetch!(opts, :limit)
    window_seconds = Keyword.get(opts, :window_seconds, 60)

    unless is_integer(limit) and limit > 0 do
      raise ArgumentError, ":limit must be a positive integer, got: #{inspect(limit)}"
    end

    unless is_integer(window_seconds) and window_seconds > 0 do
      raise ArgumentError,
            ":window_seconds must be a positive integer, got: #{inspect(window_seconds)}"
    end

    %{
      bucket: bucket,
      limit: limit,
      window_seconds: window_seconds,
      format: Keyword.get(opts, :format, :text),
      table: Keyword.get(opts, :table, @table),
      now_fun: Keyword.get(opts, :now_fun),
      trusted_proxies: Keyword.get(opts, :trusted_proxies)
    }
  end

  @impl Plug
  def call(conn, config) do
    now = current_seconds(config.now_fun)
    window_id = div(now, config.window_seconds)
    expires_at = (window_id + 1) * config.window_seconds
    ip = client_ip(conn, trusted_proxies(config.trusted_proxies))
    key = {config.bucket, ip, window_id}

    count = :ets.update_counter(config.table, key, {2, 1}, {key, 0, expires_at})

    if count <= config.limit do
      conn
    else
      retry_after = max(expires_at - now, 1)
      reject(conn, retry_after, config.format)
    end
  end

  ## Client IP and trusted-proxy handling

  @doc "Resolves the client IP, honoring X-Forwarded-For only from trusted proxies."
  def client_ip(conn, proxies \\ default_trusted_proxies()) do
    peer = normalize_ip(conn.remote_ip)

    if trusted_ip?(peer, proxies) do
      conn
      |> get_req_header("x-forwarded-for")
      |> forwarded_ips()
      |> Enum.reverse()
      |> Enum.find(&(not trusted_ip?(&1, proxies)))
      |> Kernel.||(peer)
    else
      peer
    end
  end

  @doc "Parses a comma-separated TRUSTED_PROXIES env value (IPs, CIDRs, or `none`)."
  def parse_trusted_proxies(nil), do: @default_trusted_proxies
  def parse_trusted_proxies(""), do: @default_trusted_proxies

  def parse_trusted_proxies(value) when is_binary(value) do
    case String.trim(value) do
      "" ->
        @default_trusted_proxies

      "none" ->
        []

      list ->
        list
        |> String.split(",", trim: true)
        |> Enum.map(&parse_cidr!/1)
    end
  end

  def default_trusted_proxies do
    case Application.get_env(:neu_zeit, :trusted_proxies) do
      nil -> @default_trusted_proxies
      value when is_binary(value) -> parse_trusted_proxies(value)
      proxies when is_list(proxies) -> proxies
    end
  end

  defp trusted_proxies(nil), do: default_trusted_proxies()
  defp trusted_proxies(proxies), do: proxies

  defp current_seconds(nil), do: System.system_time(:second)
  defp current_seconds(now_fun), do: now_fun.()

  defp reject(conn, retry_after, :json) do
    message = gettext("Too many requests. Wait a moment and try again.")
    body = Phoenix.json_library().encode_to_iodata!(%{error: message})

    conn
    |> put_resp_header("retry-after", Integer.to_string(retry_after))
    |> put_resp_content_type("application/json")
    |> send_resp(:too_many_requests, body)
    |> halt()
  end

  defp reject(conn, retry_after, _format) do
    message = gettext("Too many requests. Wait a moment and try again.")

    conn
    |> put_resp_header("retry-after", Integer.to_string(retry_after))
    |> put_resp_content_type("text/plain")
    |> send_resp(:too_many_requests, message)
    |> halt()
  end

  defp forwarded_ips(headers) do
    headers
    |> Enum.flat_map(&String.split(&1, ","))
    |> Enum.flat_map(fn raw ->
      case parse_ip(String.trim(raw)) do
        {:ok, ip} -> [ip]
        :error -> []
      end
    end)
  end

  defp parse_ip(text) do
    case :inet.parse_strict_address(String.to_charlist(text)) do
      {:ok, ip} -> {:ok, normalize_ip(ip)}
      {:error, _reason} -> :error
    end
  end

  defp parse_cidr!(raw) do
    entry = String.trim(raw)

    case String.split(entry, "/", parts: 2) do
      [addr] ->
        case parse_ip(addr) do
          {:ok, ip} -> {ip, max_prefix(ip)}
          :error -> raise ArgumentError, "invalid trusted proxy IP: #{inspect(entry)}"
        end

      [addr, prefix_str] ->
        with {:ok, ip} <- parse_ip(addr),
             {prefix, ""} <- Integer.parse(prefix_str),
             true <- prefix >= 0 and prefix <= max_prefix(ip) do
          {ip, prefix}
        else
          _invalid -> raise ArgumentError, "invalid trusted proxy CIDR: #{inspect(entry)}"
        end
    end
  end

  # Normalize IPv4-mapped IPv6 addresses (::ffff:a.b.c.d) from dual-stack sockets.
  defp normalize_ip({0, 0, 0, 0, 0, 0xFFFF, hi, lo}) do
    {hi >>> 8, hi &&& 0xFF, lo >>> 8, lo &&& 0xFF}
  end

  defp normalize_ip(ip), do: ip

  defp max_prefix({_, _, _, _}), do: 32
  defp max_prefix({_, _, _, _, _, _, _, _}), do: 128

  defp trusted_ip?(ip, proxies) do
    Enum.any?(proxies, fn
      {net, prefix} when is_tuple(net) and is_integer(prefix) ->
        in_cidr?(ip, normalize_ip(net), prefix)

      exact when is_tuple(exact) ->
        ip == normalize_ip(exact)
    end)
  end

  defp in_cidr?({a, b, c, d}, {na, nb, nc, nd}, prefix) do
    ip_int = (a <<< 24) + (b <<< 16) + (c <<< 8) + d
    net_int = (na <<< 24) + (nb <<< 16) + (nc <<< 8) + nd
    mask = bitmask(prefix, 32)
    (ip_int &&& mask) == (net_int &&& mask)
  end

  defp in_cidr?({_, _, _, _, _, _, _, _} = ip, {_, _, _, _, _, _, _, _} = net, prefix) do
    mask = bitmask(prefix, 128)
    (ipv6_to_int(ip) &&& mask) == (ipv6_to_int(net) &&& mask)
  end

  defp in_cidr?(_ip, _net, _prefix), do: false

  defp ipv6_to_int({a, b, c, d, e, f, g, h}) do
    (a <<< 112) + (b <<< 96) + (c <<< 80) + (d <<< 64) +
      (e <<< 48) + (f <<< 32) + (g <<< 16) + h
  end

  defp bitmask(0, _bits), do: 0
  defp bitmask(prefix, bits), do: ((1 <<< prefix) - 1) <<< (bits - prefix)
end
