defmodule NeuZeit.Solver.PlanRunsTest do
  use NeuZeit.DataCase, async: false

  import ExUnit.CaptureLog

  alias NeuZeit.{Catalog, Planning}
  alias NeuZeit.Solver.PlanRuns

  setup do
    {:ok, term} =
      Catalog.create_term(%{
        "name" => "Wintersemester 2026/27",
        "starts_on" => "2026-09-07",
        "ends_on" => "2026-12-20"
      })

    {:ok, plan} = Planning.create_plan(%{"term_id" => term.id, "name" => "Entwurf 1"})
    %{term: term, plan: plan}
  end

  test "announces the start and the finish of a run", %{plan: plan} do
    :ok = PlanRuns.subscribe(plan.id)

    assert {:ok, %DateTime{}} = PlanRuns.start_solve(plan.id)
    assert_receive {:solve_started, plan_id, %DateTime{}}, 2_000
    assert plan_id == plan.id

    # An empty term completes quickly. Check that completion is announced.
    assert_receive {:solve_finished, ^plan_id, _result}, 30_000
  end

  test "refuses a second run for the same plan", %{plan: plan} do
    :ok = PlanRuns.subscribe(plan.id)
    assert {:ok, _started} = PlanRuns.start_solve(plan.id)

    assert {:error, :already_running} = PlanRuns.start_solve(plan.id)

    assert_receive {:solve_finished, _plan_id, _result}, 30_000
  end

  test "the plan is free again once the run finishes", %{plan: plan} do
    :ok = PlanRuns.subscribe(plan.id)
    {:ok, _started} = PlanRuns.start_solve(plan.id)
    assert_receive {:solve_finished, _plan_id, _result}, 30_000

    # Give the server a moment to clear its bookkeeping before asking again.
    _ = :sys.get_state(PlanRuns)
    refute PlanRuns.running?(plan.id)
    assert {:ok, _started} = PlanRuns.start_solve(plan.id)
    assert_receive {:solve_finished, _plan_id, _result}, 30_000
  end

  test "a crashing run still reports a finish", %{plan: plan} do
    :ok = PlanRuns.subscribe(plan.id)

    # A plan that no longer exists makes solve_plan raise rather than return.
    {:ok, _} = Planning.delete_plan(Planning.get_plan!(plan.id))

    {:ok, _started} = PlanRuns.start_solve(plan.id)

    assert_receive {:solve_finished, _plan_id, result}, 30_000
    assert {:error, _reason} = result
    assert PlanRuns.last_result(plan.id) == result
  end

  test "a visitor returning after completion can see the last outcome", %{plan: plan} do
    assert PlanRuns.last_result(plan.id) == nil
    :ok = PlanRuns.subscribe(plan.id)
    {:ok, _} = PlanRuns.start_solve(plan.id)
    assert_receive {:solve_finished, _plan_id, result}, 30_000
    expected = if match?({:ok, _}, result), do: {:ok, :complete}, else: result
    assert PlanRuns.last_result(plan.id) == expected
    refute PlanRuns.running?(plan.id)
  end

  test "logs the start, outcome and duration of a run", %{plan: plan} do
    # Tests log at warning. This module runs alone, so raising the level is safe.
    previous_level = Logger.level()
    Logger.configure(level: :info)
    on_exit(fn -> Logger.configure(level: previous_level) end)
    :ok = PlanRuns.subscribe(plan.id)

    log =
      capture_log([level: :info], fn ->
        {:ok, _started} = PlanRuns.start_solve(plan.id)
        assert_receive {:solve_finished, _plan_id, _result}, 30_000
      end)

    assert log =~ "solver run started plan_id=#{plan.id}"
    assert log =~ ~r/solver run finished plan_id=#{plan.id} outcome=\S+ duration_ms=\d+/
  end

  test "restarting PlanRuns restarts the solver subtree together without disturbing Repo or PubSub" do
    repo_pid = Process.whereis(NeuZeit.Repo)
    pubsub_pid = Process.whereis(NeuZeit.PubSub)
    runner_pid = Process.whereis(NeuZeit.Solver.Runner)
    tasks_pid = Process.whereis(NeuZeit.Solver.PlanRuns.Tasks)
    runs_pid = Process.whereis(PlanRuns)

    ref = Process.monitor(runs_pid)
    Process.exit(runs_pid, :kill)
    assert_receive {:DOWN, ^ref, :process, ^runs_pid, :killed}, 2_000

    # Wait until the :one_for_all supervisor has brought every solver process back.
    assert wait_for_restarted([
             {NeuZeit.Solver.Runner, runner_pid},
             {NeuZeit.Solver.PlanRuns.Tasks, tasks_pid},
             {PlanRuns, runs_pid}
           ])

    assert Process.whereis(NeuZeit.Repo) == repo_pid
    assert Process.whereis(NeuZeit.PubSub) == pubsub_pid
  end

  defp wait_for_restarted(pairs, attempts \\ 100)
  defp wait_for_restarted(_pairs, 0), do: false

  defp wait_for_restarted(pairs, attempts) do
    ready? =
      Enum.all?(pairs, fn {name, old_pid} ->
        case Process.whereis(name) do
          pid when is_pid(pid) and pid != old_pid -> true
          _ -> false
        end
      end)

    if ready? do
      true
    else
      Process.sleep(10)
      wait_for_restarted(pairs, attempts - 1)
    end
  end
end
