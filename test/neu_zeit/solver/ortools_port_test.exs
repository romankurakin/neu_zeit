defmodule NeuZeit.Solver.OrToolsPortTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias NeuZeit.Solver.OrToolsPort

  describe "decode_result/2 and read_result/2" do
    test "decodes a bare JSON result" do
      assert {:ok, %{"ok" => true, "status" => "OPTIMAL"}} =
               OrToolsPort.decode_result(~s({"ok":true,"status":"OPTIMAL"}\n))
    end

    test "returns solver error payloads as errors" do
      assert {:error, %{"ok" => false, "status" => "INFEASIBLE"}} =
               OrToolsPort.decode_result(~s({"ok":false,"status":"INFEASIBLE"}))
    end

    test "reports invalid JSON result as a protocol error and logs process output" do
      log =
        capture_log(fn ->
          assert {:error, %{"status" => "PROTOCOL_ERROR", "output" => "stderr note"}} =
                   OrToolsPort.decode_result("not json", "stderr note")
        end)

      assert log =~ "undecodable"
      assert log =~ "stderr note"
    end

    test "reports a missing result file as a protocol error and logs process output" do
      missing = Path.join(System.tmp_dir!(), "neu_zeit_missing_#{Ecto.UUID.generate()}.json")

      log =
        capture_log(fn ->
          assert {:error, %{"status" => "PROTOCOL_ERROR", "output" => "uv warning"}} =
                   OrToolsPort.read_result(missing, "uv warning")
        end)

      assert log =~ "result file"
      assert log =~ "uv warning"
    end
  end

  describe "result file protocol" do
    test "decodes the result file even when the solver prints noise and fake JSON to stdout" do
      script =
        write_temp_script!("""
        import json, sys
        print("noisy stdout line")
        print(json.dumps({"ok": False, "status": "FAKE_STDOUT"}))
        print("noisy stderr line", file=sys.stderr)
        with open(sys.argv[2], "w", encoding="utf-8") as fh:
            json.dump({"ok": True, "status": "OPTIMAL", "assignment": {}}, fh)
        """)

      on_exit(fn -> File.rm(script) end)

      assert {:ok, %{"ok" => true, "status" => "OPTIMAL", "assignment" => %{}}} =
               OrToolsPort.solve(%{solver: %{time_limit: 1}},
                 script_path: script,
                 timeout: 30_000
               )
    end

    test "reports PROTOCOL_ERROR when the solver exits 0 without writing the result file" do
      script =
        write_temp_script!("""
        import sys
        print("nothing written", file=sys.stderr)
        """)

      on_exit(fn -> File.rm(script) end)

      log =
        capture_log(fn ->
          assert {:error, %{"status" => "PROTOCOL_ERROR", "output" => output}} =
                   OrToolsPort.solve(%{solver: %{time_limit: 1}},
                     script_path: script,
                     timeout: 30_000
                   )

          assert output =~ "nothing written"
        end)

      assert log =~ "nothing written"
    end

    test "reports PROTOCOL_ERROR when the result file contains invalid JSON" do
      script =
        write_temp_script!("""
        import sys
        print("corrupt output log", file=sys.stderr)
        with open(sys.argv[2], "w", encoding="utf-8") as fh:
            fh.write("{not valid")
        """)

      on_exit(fn -> File.rm(script) end)

      log =
        capture_log(fn ->
          assert {:error, %{"status" => "PROTOCOL_ERROR", "output" => output}} =
                   OrToolsPort.solve(%{solver: %{time_limit: 1}},
                     script_path: script,
                     timeout: 30_000
                   )

          assert output =~ "corrupt output log"
        end)

      assert log =~ "corrupt output log"
    end

    test "returns OUT_OF_MEMORY when the solver exceeds a tiny memory limit" do
      session_ids = Enum.map(1..60, &"s#{&1}")

      spec = %{
        grid: %{days_count: 6, slots_per_day: 6},
        rooms: Enum.map(1..10, &%{id: "r#{&1}", building_id: "b1"}),
        sessions:
          Enum.map(session_ids, fn id ->
            %{id: id, allowed_rooms: Enum.map(1..10, &"r#{&1}"), weeks: [1, 2, 3, 4]}
          end),
        fixed: %{},
        current: %{},
        hard: %{
          room_groups: Enum.map(1..10, &%{room_id: "r#{&1}", session_ids: session_ids}),
          exclusive_groups: []
        },
        soft: %{
          weights: %{building: 0, gaps: 0, sequence: 0, perturbation: 0},
          building_groups: [],
          gap_groups: [],
          sequence_pairs: []
        },
        requirements: %{all_sessions_placed: true},
        solver: %{time_limit: 5, gap: 0.01, workers: 1}
      }

      assert {:error, %{"ok" => false, "status" => "OUT_OF_MEMORY"}} =
               OrToolsPort.solve(spec, max_memory_mb: 1, timeout: 30_000)
    end

    test "solver exits on stdin EOF when the owning BEAM task is brutally killed" do
      pid_file = Path.join(System.tmp_dir!(), "neu_zeit_watchdog_#{Ecto.UUID.generate()}.pid")
      solver_dir = Application.app_dir(:neu_zeit, "priv/solver")

      script =
        write_temp_script!("""
        import os, sys, time
        sys.path.insert(0, #{inspect(solver_dir)})
        import solve
        solve.start_parent_watchdog()
        with open(#{inspect(pid_file)}, "w", encoding="utf-8") as fh:
            fh.write(str(os.getpid()))
        time.sleep(30)
        """)

      on_exit(fn ->
        File.rm(script)
        File.rm(pid_file)
      end)

      task =
        Task.async(fn ->
          OrToolsPort.solve(%{solver: %{time_limit: 30}},
            script_path: script,
            timeout: 30_000
          )
        end)

      os_pid = wait_for_pid!(pid_file, 5_000)
      # Brutally killing the BEAM task closes the Erlang Port without running
      # OrToolsPort's terminate_port/1; solve.start_parent_watchdog must exit.
      Task.shutdown(task, :brutal_kill)

      assert wait_for_exit?(os_pid, 3_000)
    end
  end

  defp wait_for_pid!(path, remaining_ms) when remaining_ms > 0 do
    case File.read(path) do
      {:ok, content} when content != "" ->
        String.trim(content)

      _not_ready ->
        Process.sleep(50)
        wait_for_pid!(path, remaining_ms - 50)
    end
  end

  defp wait_for_pid!(path, _remaining_ms), do: flunk("timed out waiting for PID file #{path}")

  defp wait_for_exit?(os_pid, remaining_ms) when remaining_ms > 0 do
    case System.cmd("kill", ["-0", os_pid], stderr_to_stdout: true) do
      {_out, 0} ->
        Process.sleep(50)
        wait_for_exit?(os_pid, remaining_ms - 50)

      {_out, _nonzero} ->
        true
    end
  end

  defp wait_for_exit?(_os_pid, _remaining_ms), do: false

  defp write_temp_script!(source) do
    path = Path.join(System.tmp_dir!(), "neu_zeit_test_solver_#{Ecto.UUID.generate()}.py")
    File.write!(path, source)
    path
  end

  test "runs the uv-managed solver contract" do
    spec = %{
      grid: %{days_count: 1, slots_per_day: 2},
      rooms: [%{id: "room-a", building_id: "main"}],
      sessions: [
        %{
          id: "s1",
          allowed_rooms: ["room-a"],
          weeks: [1, 2]
        },
        %{
          id: "s2",
          allowed_rooms: ["room-a"],
          weeks: [1]
        }
      ],
      fixed: %{},
      current: %{},
      hard: %{
        room_groups: [%{room_id: "room-a", session_ids: ["s1", "s2"]}],
        exclusive_groups: [%{session_ids: ["s1", "s2"]}]
      },
      soft: %{
        weights: %{building: 0, gaps: 0, sequence: 0, perturbation: 0},
        building_groups: [],
        gap_groups: [],
        sequence_pairs: []
      },
      requirements: %{all_sessions_placed: true},
      solver: %{time_limit: 1, gap: 0.01, workers: 1}
    }

    assert {:ok,
            %{
              "ok" => true,
              "status" => status,
              "backend" => "cp_sat",
              "unplaced" => [],
              "assignment" => assignment
            }} = OrToolsPort.solve(spec, timeout: 30_000)

    assert status in ["OPTIMAL", "FEASIBLE"]
    assert Map.keys(assignment) |> Enum.sort() == ["s1", "s2"]
    assert assignment["s1"]["room"] == "room-a"
    assert assignment["s2"]["room"] == "room-a"
    refute assignment["s1"]["slot"] == assignment["s2"]["slot"]
  end

  test "real solver emits null rooms and permits unrelated online sessions at one time" do
    spec = %{
      grid: %{days_count: 1, slots_per_day: 1},
      rooms: [%{id: "room-a", building_id: "main"}],
      sessions: [
        %{id: "online-a", delivery_mode: "online", allowed_rooms: [], weeks: [1]},
        %{id: "online-b", delivery_mode: "online", allowed_rooms: [], weeks: [1]}
      ],
      fixed: %{},
      current: %{},
      hard: %{room_groups: [], exclusive_groups: []},
      soft: %{
        weights: %{building: 0, gaps: 0, sequence: 0, perturbation: 0},
        building_groups: [],
        gap_groups: [],
        sequence_pairs: []
      },
      requirements: %{all_sessions_placed: true},
      solver: %{time_limit: 1, gap: 0.0, workers: 1}
    }

    assert {:ok, %{"ok" => true, "assignment" => assignment}} =
             OrToolsPort.solve(spec, timeout: 30_000)

    assert assignment == %{
             "online-a" => %{"day" => 1, "slot" => 1, "room" => nil},
             "online-b" => %{"day" => 1, "slot" => 1, "room" => nil}
           }
  end

  test "solver avoids days whose weeks collide with excluded dates" do
    spec = %{
      grid: %{days_count: 2, slots_per_day: 1},
      excluded_cells: [%{week: 1, day: 1}],
      rooms: [%{id: "room-a", building_id: "main"}],
      sessions: [%{id: "s1", allowed_rooms: ["room-a"], weeks: [1]}],
      fixed: %{},
      current: %{},
      hard: %{
        room_groups: [%{room_id: "room-a", session_ids: ["s1"]}],
        exclusive_groups: []
      },
      soft: %{
        weights: %{building: 0, gaps: 0, sequence: 0, perturbation: 0, excluded_days: 10},
        building_groups: [],
        gap_groups: [],
        sequence_pairs: []
      },
      requirements: %{all_sessions_placed: true},
      solver: %{time_limit: 1, gap: 0.0, workers: 1}
    }

    assert {:ok, %{"ok" => true, "status" => "OPTIMAL", "assignment" => assignment}} =
             OrToolsPort.solve(spec, timeout: 30_000)

    assert assignment["s1"]["day"] == 2
  end

  test "solver respects duration and allowed start cells" do
    spec = %{
      grid: %{days_count: 1, slots_per_day: 4},
      rooms: [%{id: "room-a", building_id: "main"}],
      sessions: [
        %{
          id: "long",
          allowed_rooms: ["room-a"],
          allowed_starts: [%{day: 1, slot: 1}],
          duration_slots: 2,
          weeks: [1]
        },
        %{
          id: "after",
          allowed_rooms: ["room-a"],
          allowed_starts: [%{day: 1, slot: 2}, %{day: 1, slot: 3}],
          duration_slots: 1,
          weeks: [1]
        }
      ],
      fixed: %{},
      current: %{},
      hard: %{
        room_groups: [%{room_id: "room-a", session_ids: ["long", "after"]}],
        exclusive_groups: []
      },
      soft: %{
        weights: %{
          building: 0,
          gaps: 0,
          sequence: 0,
          perturbation: 0,
          excluded_days: 0
        },
        building_groups: [],
        gap_groups: [],
        sequence_pairs: []
      },
      requirements: %{all_sessions_placed: true},
      solver: %{time_limit: 1, gap: 0.0, workers: 1}
    }

    assert {:ok, %{"status" => "OPTIMAL", "assignment" => assignment}} =
             OrToolsPort.solve(spec, timeout: 30_000)

    assert assignment["long"]["slot"] == 1
    assert assignment["after"]["slot"] == 3
  end

  test "solver minimizes active teaching days for a weekly resource group" do
    session_ids = ["s1", "s2", "s3"]

    spec = %{
      grid: %{days_count: 3, slots_per_day: 3},
      rooms: [%{id: "room-a", building_id: "main"}],
      sessions:
        Enum.map(session_ids, fn id ->
          %{id: id, allowed_rooms: ["room-a"], weeks: [1]}
        end),
      fixed: %{},
      current: %{},
      hard: %{
        room_groups: [%{room_id: "room-a", session_ids: session_ids}],
        exclusive_groups: [%{session_ids: session_ids}]
      },
      soft: %{
        weights: %{
          building: 0,
          gaps: 10,
          active_days: 10,
          sequence: 0,
          perturbation: 0,
          excluded_days: 0
        },
        building_groups: [],
        gap_groups: [%{week: 1, session_ids: session_ids}],
        active_day_groups: [%{week: 1, session_ids: session_ids}],
        sequence_pairs: []
      },
      requirements: %{all_sessions_placed: true},
      solver: %{time_limit: 1, gap: 0.0, workers: 1}
    }

    assert {:ok, %{"status" => "OPTIMAL", "assignment" => assignment}} =
             OrToolsPort.solve(spec, timeout: 30_000)

    assert assignment
           |> Map.values()
           |> Enum.map(& &1["day"])
           |> Enum.uniq()
           |> length() == 1
  end
end
