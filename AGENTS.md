# NeuZeit agent instructions

Rules below cover only invariants that linters, formatters and tests cannot check on their own.

## Development environment

Run Mix, Elixir, Node and Python solver commands inside the development container rather than on the host:

```sh
docker compose exec application mix precommit
docker compose exec -T application mix ci
```

## Concurrency and database locks

Acquire schedule write locks in one fixed order inside transactions to prevent deadlocks: first `NeuZeit.Planning.SharedResources.lock!()`, then `Term` `FOR UPDATE`, then `Plan` `FOR UPDATE`.

## Zero-downtime migrations

Oracle deployments run `migrate` before switching Caddy from the active blue or green slot to the new release.

Keep every migration backward-compatible with the currently running release.

Never drop or rename a table, column or constraint in one step while the previous release still reads or writes it; split destructive changes across two releases.

## Constraint parity

Any change to scheduling rules or soft objectives must stay aligned across all four layers:

- Database constraints in `priv/repo/migrations/`

- Elixir validators in `NeuZeit.Constraints.Hard`, `NeuZeit.Constraints.AutomaticWeeks`, `NeuZeit.Planning.SharedResources` and `NeuZeit.Solver.ResultValidator`

- Python CP-SAT solver in `priv/solver/solve.py`, updating both the main model and `conflict_model`

- Board suggestions and metrics in `NeuZeit.Planning.Repairs` and `NeuZeit.Planning.Quality`

## Oracle demonstration host

`cloud-init` writes `deploy/oracle/host.py` and the Compose files once when creating the VMs; repeat deployments do not overwrite them.

Any change to `host.py` or `deploy/oracle/compose.*.yaml` that affects running hosts requires explicit operator migration steps in `deploy/oracle/README.md`.

## Terminology and writing

Read `docs/domain-language.md` before naming domain concepts in code, APIs, UI or documentation.

Use the `project-writer` skill (`.agents/skills/project-writer/SKILL.md`) when writing or editing UI copy, Gettext translations (`en`, `ru`, `de`), documentation or comments.
