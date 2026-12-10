defmodule NeuZeit.Solver.OrToolsPort do
  @behaviour NeuZeit.Solver

  require Logger

  @timeout_buffer_ms 15_000

  @impl true
  def solve(spec, opts \\ []) do
    solver_dir = Keyword.get(opts, :solver_dir, Application.app_dir(:neu_zeit, "priv/solver"))
    script_path = Keyword.get(opts, :script_path, Path.join(solver_dir, "solve.py"))
    {spec_path, result_path} = write_spec!(spec)
    timeout = Keyword.get(opts, :timeout, timeout_from_spec(spec))
    env = solver_env(opts)

    args = [
      "run",
      "--locked",
      "--project",
      solver_dir,
      "python",
      script_path,
      spec_path,
      result_path
    ]

    try do
      case run_command("uv", args, timeout, env) do
        {:timeout, output} ->
          timeout_error(timeout, output)

        {output, 0} ->
          read_result(result_path, output)

        {output, status} ->
          Logger.error("solver exited with status #{status}: #{output}")

          {:error,
           %{
             "status" => "CRASHED",
             "error" => "solver exited with status #{status}",
             "output" => output
           }}
      end
    after
      File.rm(spec_path)
      File.rm(result_path)
    end
  rescue
    error -> {:error, Exception.message(error)}
  end

  defp write_spec!(spec) do
    run_id = Ecto.UUID.generate()
    tmp_dir = System.tmp_dir!()
    spec_path = Path.join(tmp_dir, "neu_zeit_solver_#{run_id}.spec.json")
    result_path = Path.join(tmp_dir, "neu_zeit_solver_#{run_id}.result.json")

    File.write!(spec_path, Jason.encode!(spec), [:exclusive])
    {spec_path, result_path}
  end

  defp solver_env(opts) do
    case Keyword.get(opts, :max_memory_mb, Application.get_env(:neu_zeit, :solver_max_memory_mb)) do
      nil ->
        []

      mb when is_integer(mb) and mb > 0 ->
        [{~c"SOLVER_MAX_MEMORY_MB", Integer.to_charlist(mb)}]

      other ->
        raise ArgumentError,
              ":max_memory_mb must be a positive integer or nil, got: #{inspect(other)}"
    end
  end

  defp run_command(command, args, timeout, env) do
    command_path = System.find_executable(command) || raise "#{command} executable not found"

    port_opts =
      [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        :use_stdio,
        args: args
      ] ++ if(env == [], do: [], else: [env: env])

    port = Port.open({:spawn_executable, command_path}, port_opts)

    collect_output(port, [], deadline(timeout))
  end

  defp collect_output(port, chunks, deadline) do
    timeout = max(deadline - System.monotonic_time(:millisecond), 0)

    receive do
      {^port, {:data, data}} ->
        collect_output(port, [data | chunks], deadline)

      {^port, {:exit_status, status}} ->
        {chunks |> Enum.reverse() |> IO.iodata_to_binary(), status}
    after
      timeout ->
        terminate_port(port)
        {:timeout, chunks |> Enum.reverse() |> IO.iodata_to_binary()}
    end
  end

  # Closing the port closes stdin, which triggers solve.py's EOF watchdog.
  # Keep explicit process-tree termination as defense-in-depth for wrapper
  # scripts or processes stuck before the watchdog starts. Rescue handles a
  # process that exits between the receive timeout and the close call.
  defp terminate_port(port) do
    os_pid =
      case Port.info(port, :os_pid) do
        {:os_pid, os_pid} -> os_pid
        nil -> nil
      end

    try do
      Port.close(port)
    rescue
      ArgumentError -> :ok
    end

    if os_pid, do: kill_process_tree(os_pid)
  end

  defp kill_process_tree(os_pid) do
    pid = Integer.to_string(os_pid)
    System.cmd("pkill", ["-KILL", "-P", pid], stderr_to_stdout: true)
    System.cmd("kill", ["-KILL", pid], stderr_to_stdout: true)
    :ok
  end

  defp deadline(timeout), do: System.monotonic_time(:millisecond) + timeout

  defp timeout_from_spec(spec) do
    spec
    |> solver_time_limit()
    |> case do
      seconds when is_integer(seconds) -> seconds * 1_000 + @timeout_buffer_ms
      seconds when is_float(seconds) -> trunc(seconds * 1_000) + @timeout_buffer_ms
      _ -> 180_000 + @timeout_buffer_ms
    end
  end

  defp solver_time_limit(%{solver: %{time_limit: time_limit}}), do: time_limit
  defp solver_time_limit(%{"solver" => %{"time_limit" => time_limit}}), do: time_limit
  defp solver_time_limit(_spec), do: nil

  defp timeout_error(timeout, output) do
    {:error,
     %{
       "status" => "TIMEOUT",
       "error" => "solver timed out after #{timeout}ms",
       "output" => output
     }}
  end

  def read_result(result_path, process_output \\ "") do
    case File.read(result_path) do
      {:ok, content} ->
        decode_result(content, process_output)

      {:error, reason} ->
        Logger.error(
          "solver did not produce a readable result file (#{inspect(reason)}): #{process_output}"
        )

        {:error,
         %{
           "status" => "PROTOCOL_ERROR",
           "error" => "solver did not produce a result file",
           "output" => process_output
         }}
    end
  end

  def decode_result(content, process_output \\ "") do
    case Jason.decode(content) do
      {:ok, result} when is_map(result) ->
        decoded_result(result)

      _invalid ->
        Logger.error("solver produced undecodable result: #{content} (log: #{process_output})")

        {:error,
         %{
           "status" => "PROTOCOL_ERROR",
           "error" => "solver produced invalid JSON",
           "output" => process_output
         }}
    end
  end

  defp decoded_result(%{"ok" => true} = result), do: {:ok, result}
  defp decoded_result(result), do: {:error, result}
end
