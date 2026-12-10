defmodule NeuZeit.Solver.Supervisor do
  @moduledoc """
  Supervises the solver pool, run task supervisor and per-plan coordinator together.

  Uses `:one_for_all` so a crash in `PlanRuns` never leaves orphaned tasks writing
  results while a restarted coordinator accepts a duplicate run for the same plan,
  without restarting the repository, PubSub or web endpoint.
  """

  use Supervisor

  def start_link(opts \\ []) do
    name = Keyword.get(opts, :name, __MODULE__)
    Supervisor.start_link(__MODULE__, opts, name: name)
  end

  @impl true
  def init(_opts) do
    children = [
      NeuZeit.Solver.Runner,
      {Task.Supervisor, name: NeuZeit.Solver.PlanRuns.Tasks},
      NeuZeit.Solver.PlanRuns
    ]

    Supervisor.init(children, strategy: :one_for_all)
  end
end
