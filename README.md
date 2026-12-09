# NeuZeit

[![Checks](https://github.com/romankurakin/neu_zeit/actions/workflows/checks.yml/badge.svg?branch=main)](https://github.com/romankurakin/neu_zeit/actions/workflows/checks.yml?query=branch%3Amain)

Create, check and publish teaching timetables.

The `application` container runs the Phoenix server: the LiveView interface, the JSON API under `/api` and the timetable solver, a Python OR-Tools CP-SAT script that the server starts for each calculation. The `database` container runs PostgreSQL; the application applies migrations on start (development) or through the `migrate` service (production).

## Development

Requires Docker with Compose.

```sh
docker compose up --build --wait --wait-timeout 600 application
```

Open [localhost:4000](http://localhost:4000). [Components](http://localhost:4000/dev/storybook).

The interface asks the administrator to sign in; there are no passwords. Enter `admin@example.com` on the sign-in page and open the link from the letter at [localhost:4000/dev/mailbox](http://localhost:4000/dev/mailbox). The account page adds passkeys, which sign in without a letter; the Administrators page lets other addresses sign in. Set `ADMIN_EMAIL` in the container's environment for another first address. Changing administrators or passkeys asks for a sign-in from the last 10 minutes. API requests send `Authorization: Bearer dev` in development.

```sh
docker compose exec application console                     # IEx on the running server
docker compose exec application bash                        # Container shell
docker compose exec -T application console eval 'EXPRESSION' # Evaluate on the server
docker compose stop                                         # Stop; keep data
```

In VS Code, use **Dev Containers: Reopen in Container**.

To discard local data and start empty:

```sh
docker compose stop application
docker compose run --rm application mix ecto.reset
docker compose up --wait --wait-timeout 600 application
```

To fill an empty database with fictional demonstration data (a term, rooms, teachers, groups, 20 courses, teaching load and a draft plan):

```sh
docker compose exec application mix run priv/repo/seeds.exs
```

## Checks and dependencies

```sh
docker compose exec application mix precommit   # Format, Ruff, tests
docker compose exec application mix test --cover # Tests with a coverage report in cover/
docker compose exec application mix dialyzer    # Elixir type analysis
docker compose exec application mix npm.install # Update npm.lock after package.json edits
```

## Deployment

Copy `.env.example` to `.env`. Set the domain, secrets, the first administrator's address in `ADMIN_EMAIL` and SMTP for sign-in letters. Configure an HTTPS proxy to forward the host and protocol to `127.0.0.1:4000`. Passkeys work only over HTTPS on the domain in `PHX_HOST`; a passkey created for one domain does not sign in on another.

```sh
docker compose -f compose.prod.yaml build application
docker compose -f compose.prod.yaml up -d database
docker compose -f compose.prod.yaml run --rm migrate && \
  docker compose -f compose.prod.yaml up -d application
```

Without SMTP, or when a letter does not arrive, print a sign-in link for `ADMIN_EMAIL` on the server:

```sh
docker compose -f compose.prod.yaml exec application bin/sign-in-link
```

`/api` requires `Authorization: Bearer` with the `API_TOKEN` from `.env`; without it the API answers 401 to every request. A 401 names the scheme in `WWW-Authenticate`.

`GET /health` answers 200 when the application can query PostgreSQL and 503 when it cannot. Compose health checks use it.

The log records every request except health checks and sign-in links with its duration, and every solver run with its outcome and duration.

## Oracle demonstration host

[Oracle setup and commands](deploy/oracle/README.md). Resource Manager creates Always Free infrastructure; Run Command deploys Docker Compose releases without SSH. Repeat deployments preserve PostgreSQL. Undeploy deletes the Oracle demo and its backups.

## Guides

- [Administrator guide](docs/admin-scheduling-guide.md).
- [Domain language](docs/domain-language.md).
- [Writing skill](.agents/skills/project-writer/SKILL.md).
