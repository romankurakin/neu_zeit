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

## Elixir, OTP and Ecto guidelines

- Never call `String.to_atom/1` on user input, and always pass `[:safe]` to `:erlang.binary_to_term/2`.

- Keep long-running or blocking work out of LiveView processes using `Task.Supervisor`, `start_async/3` or `NeuZeit.Solver.PlanRuns`.

- Prefer `Process.send_after/3` armed only while active over unconditional `:timer.send_interval/3` in LiveViews.

- Supervise tightly coupled processes together (for example, `NeuZeit.Solver.Supervisor` uses `:one_for_all` for `Runner`, `PlanRuns.Tasks` and `PlanRuns`).

- Use `:persistent_term` only for rarely changing or static read-heavy data (such as `Settings.timezones/0`), and ETS for concurrent mutable counters (such as `NeuZeitWeb.RateLimit`).

- Preload every association a validator or template reads; `NeuZeit.Constraints.Hard` raises on `%Ecto.Association.NotLoaded{}`.

- Keep Ecto queries and writes inside context modules (`Catalog`, `Planning`, `Accounts`, `Curriculum`, `Settings`), not in LiveViews or controllers.

- Validate untrusted input in changesets and never pass raw `params` straight into `Repo` operations without explicit `cast/3`.

## Phoenix 1.8, LiveView and assets

- Wrap administrator LiveView templates in `<Layouts.app flash={@flash} ...>` and use verified routes (`~p"/..."`) for links, redirects and `push_patch`/`push_navigate`.

- Keep `<.link navigate={...}>` and `<.link patch={...}>`; never use deprecated `live_redirect` or `live_patch`.

- Build forms with `to_form/2` and render them with `<.form for={@form}>` and `<.input field={@form[:field]}>`; never access raw changesets in templates.

- Use `Phoenix.LiveView.stream/3` for unbounded or large lists (`phx-update="stream"` on the container with `id` and `for={{dom_id, item} <- @streams.items}`).

- Use colocated hooks (`<script :type={Phoenix.LiveView.ColocatedHook} name=".HookName">`) for component-scoped browser behaviour; Volt compiles and type-checks `assets/js/**/*.ts` and colocated JS via `mix assets.lint` (this project uses Volt, not esbuild).

- Use Tailwind v4 (`@import "tailwindcss"` in `assets/css/app.css`), daisyUI variants and the typography utilities (`type-display`, `type-title`, `type-heading`, `type-body`, `type-detail`); render icons with `<.icon name="hero-..." />`.

- Update all three Gettext catalogues (`en`, `ru`, `de`) with reviewed, non-fuzzy translations whenever adding or editing `gettext`/`ngettext` calls; `NeuZeitWeb.LocaleTest` enforces completeness.

