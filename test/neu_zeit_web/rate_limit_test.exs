defmodule NeuZeitWeb.RateLimitTest do
  use NeuZeitWeb.ConnCase, async: true

  import Plug.Test

  alias NeuZeitWeb.RateLimit

  defp new_table do
    table = :ets.new(:rate_limit_test, [:set, :public])
    on_exit(fn -> if :ets.info(table) != :undefined, do: :ets.delete(table) end)
    table
  end

  defp next_public_ip do
    n = :erlang.unique_integer([:positive])
    {203, 0, 113, rem(n, 250) + 1}
  end

  defp format_ip({a, b, c, d}), do: "#{a}.#{b}.#{c}.#{d}"

  describe "fixed-window plug" do
    test "allows requests up to the limit and rejects the next with 429 and Retry-After" do
      table = new_table()

      opts =
        RateLimit.init(
          bucket: :test_limit,
          limit: 3,
          window_seconds: 60,
          table: table,
          now_fun: fn -> 125 end
        )

      ip = {198, 51, 100, 10}

      for _ <- 1..3 do
        conn = %{conn(:post, "/sign-in/link") | remote_ip: ip} |> RateLimit.call(opts)
        refute conn.halted
      end

      rejected = %{conn(:post, "/sign-in/link") | remote_ip: ip} |> RateLimit.call(opts)
      assert rejected.halted
      assert rejected.status == 429
      # Window [120, 180) at t=125 leaves 55 seconds.
      assert get_resp_header(rejected, "retry-after") == ["55"]
      assert rejected.resp_body =~ "Too many requests"
    end

    test "resets the counter once the window advances" do
      table = new_table()
      {:ok, clock} = Agent.start_link(fn -> 100 end)
      on_exit(fn -> if Process.alive?(clock), do: Agent.stop(clock) end)

      opts =
        RateLimit.init(
          bucket: :test_reset,
          limit: 2,
          window_seconds: 60,
          table: table,
          now_fun: fn -> Agent.get(clock, & &1) end
        )

      ip = {198, 51, 100, 20}

      for _ <- 1..2 do
        refute RateLimit.call(%{conn(:post, "/x") | remote_ip: ip}, opts).halted
      end

      assert RateLimit.call(%{conn(:post, "/x") | remote_ip: ip}, opts).status == 429

      # Advance into the next fixed window [120, 180).
      Agent.update(clock, fn _ -> 120 end)
      refute RateLimit.call(%{conn(:post, "/x") | remote_ip: ip}, opts).halted
    end

    test "isolates counters by bucket and by client IP" do
      table = new_table()

      opts_a =
        RateLimit.init(
          bucket: :bucket_a,
          limit: 1,
          window_seconds: 60,
          table: table,
          now_fun: fn -> 60 end
        )

      opts_b =
        RateLimit.init(
          bucket: :bucket_b,
          limit: 1,
          window_seconds: 60,
          table: table,
          now_fun: fn -> 60 end
        )

      ip_1 = {198, 51, 100, 31}
      ip_2 = {198, 51, 100, 32}

      refute RateLimit.call(%{conn(:post, "/a") | remote_ip: ip_1}, opts_a).halted
      assert RateLimit.call(%{conn(:post, "/a") | remote_ip: ip_1}, opts_a).status == 429

      refute RateLimit.call(%{conn(:post, "/b") | remote_ip: ip_1}, opts_b).halted
      refute RateLimit.call(%{conn(:post, "/a") | remote_ip: ip_2}, opts_a).halted
    end

    test "returns JSON error payload when format is :json" do
      table = new_table()

      opts =
        RateLimit.init(
          bucket: :json_bucket,
          limit: 1,
          window_seconds: 60,
          format: :json,
          table: table,
          now_fun: fn -> 10 end
        )

      ip = {198, 51, 100, 40}
      refute RateLimit.call(%{conn(:post, "/p") | remote_ip: ip}, opts).halted

      rejected = RateLimit.call(%{conn(:post, "/p") | remote_ip: ip}, opts)
      assert rejected.status == 429
      assert get_resp_header(rejected, "retry-after") == ["50"]
      assert %{"error" => message} = Jason.decode!(rejected.resp_body)
      assert message =~ "Too many requests"
    end

    test "sweep removes expired windows and keeps active windows" do
      table = new_table()

      opts =
        RateLimit.init(
          bucket: :sweep,
          limit: 5,
          window_seconds: 60,
          table: table,
          now_fun: fn -> 10 end
        )

      RateLimit.call(%{conn(:post, "/x") | remote_ip: {198, 51, 100, 50}}, opts)

      assert RateLimit.sweep(table, 59) == 0
      assert :ets.info(table, :size) == 1
      assert RateLimit.sweep(table, 60) == 1
      assert :ets.info(table, :size) == 0
    end
  end

  describe "client_ip/2 and X-Forwarded-For handling" do
    test "uses the rightmost untrusted address when peer is a trusted proxy" do
      # Loopback (Caddy on host), IPv4-mapped IPv6, and Docker bridge gateway.
      for proxy_ip <- [{127, 0, 0, 1}, {0, 0, 0, 0, 0, 0xFFFF, 0x7F00, 0x0001}, {172, 18, 0, 1}] do
        conn =
          %{conn(:post, "/sign-in/link") | remote_ip: proxy_ip}
          |> put_req_header("x-forwarded-for", "1.1.1.1, 203.0.113.7")

        assert RateLimit.client_ip(conn) == {203, 0, 113, 7}
      end
    end

    test "ignores X-Forwarded-For when peer is not a trusted proxy" do
      conn =
        %{conn(:post, "/sign-in/link") | remote_ip: {198, 51, 100, 99}}
        |> put_req_header("x-forwarded-for", "203.0.113.7")

      assert RateLimit.client_ip(conn) == {198, 51, 100, 99}
    end

    test "falls back to peer IP when X-Forwarded-For is missing or malformed" do
      missing = %{conn(:post, "/sign-in/link") | remote_ip: {127, 0, 0, 1}}
      assert RateLimit.client_ip(missing) == {127, 0, 0, 1}

      malformed =
        %{conn(:post, "/sign-in/link") | remote_ip: {127, 0, 0, 1}}
        |> put_req_header("x-forwarded-for", "not-an-ip")

      assert RateLimit.client_ip(malformed) == {127, 0, 0, 1}
    end

    test "parses TRUSTED_PROXIES strings including none, single IPs and CIDRs" do
      assert RateLimit.parse_trusted_proxies("none") == []

      assert RateLimit.parse_trusted_proxies("127.0.0.1, 10.0.0.0/8") == [
               {{127, 0, 0, 1}, 32},
               {{10, 0, 0, 0}, 8}
             ]
    end
  end

  describe "sign-in routes integration" do
    @tag :signed_out
    test "rate-limits POST /sign-in/link per forwarded client IP behind Caddy and preserves per-user throttle" do
      ip_a = format_ip(next_public_ip())
      ip_b = format_ip(next_public_ip())

      # Five requests from client A succeed, while the existing per-user
      # 60-second email throttle sends only one email for admin@example.com.
      for _ <- 1..5 do
        conn =
          build_conn()
          |> Map.put(:remote_ip, {127, 0, 0, 1})
          |> put_req_header("x-forwarded-for", ip_a)
          |> post(~p"/sign-in/link", %{"email" => "admin@example.com"})

        assert redirected_to(conn) == ~p"/sign-in"
      end

      assert_received {:email, _first}
      refute_received {:email, _second}

      # Sixth request from client A is rejected with 429 + Retry-After.
      limited =
        build_conn()
        |> Map.put(:remote_ip, {127, 0, 0, 1})
        |> put_req_header("x-forwarded-for", "9.9.9.9, #{ip_a}")
        |> post(~p"/sign-in/link", %{"email" => "someone@example.com"})

      assert limited.status == 429
      assert [retry] = get_resp_header(limited, "retry-after")
      assert String.to_integer(retry) in 1..60

      # A different client IP behind the same proxy still has its own budget.
      other =
        build_conn()
        |> Map.put(:remote_ip, {127, 0, 0, 1})
        |> put_req_header("x-forwarded-for", ip_b)
        |> post(~p"/sign-in/link", %{"email" => "someone@example.com"})

      assert redirected_to(other) == ~p"/sign-in"
    end

    @tag :signed_out
    test "rate-limits passkey sign-in routes with JSON 429 responses" do
      ip = next_public_ip()

      for _ <- 1..20 do
        conn =
          build_conn()
          |> Map.put(:remote_ip, ip)
          |> post(~p"/sign-in/challenge", %{})

        assert conn.status == 200
      end

      limited =
        build_conn()
        |> Map.put(:remote_ip, ip)
        |> post(~p"/sign-in/passkey", %{})

      assert limited.status == 429
      assert [retry] = get_resp_header(limited, "retry-after")
      assert String.to_integer(retry) in 1..60
      assert %{"error" => message} = json_response(limited, 429)
      assert message =~ "Too many requests"
    end
  end
end
