"""Root-owned Run Command entry point. Application updates never manage PostgreSQL."""

import datetime
import fcntl
import hashlib
import json
import os
import re
import secrets
import shutil
import subprocess
import sys
import tarfile
import tempfile
import urllib.request
from pathlib import Path

ROOT = Path("/opt/neu-zeit")
MAX_ARCHIVE = 100 * 1024**2
MAX_BACKUP = 1024**3
SHA = r"[0-9a-f]{40}"
# Sign-in settings from the operator; the application reads the same names.
SETTINGS = (
    "ADMIN_EMAIL",
    "SMTP_HOST",
    "SMTP_PORT",
    "SMTP_USERNAME",
    "SMTP_PASSWORD",
    "MAIL_FROM",
)
# Printable ASCII without ' or \, so a value cannot end its single quotes early.
VALUE = r"[\x20-\x26\x28-\x5b\x5d-\x7e]{1,255}"


def write(path, content):
    temporary = path.with_suffix(path.suffix + ".new")
    temporary.write_text(content)
    temporary.chmod(0o600)
    temporary.replace(path)


def run(*args, env=None, output=None):
    # Build and migration output stays in a root-only log, not command payloads.
    with (ROOT / "operation.log").open("ab") as log:
        result = subprocess.run(args, env=env, stdout=output or log, stderr=log)
    if result.returncode:
        raise RuntimeError(
            "Operation failed: " + args[0] + "; inspect /opt/neu-zeit/operation.log"
        )


def compose(kind, *args, slot=None, revision=None):
    env = os.environ.copy()
    command = ["docker", "compose", "-f", str(ROOT / ("compose." + kind + ".yaml"))]
    if slot:
        env.update(REVISION=revision, APP_PORT="4001" if slot == "blue" else "4002")
        command += ["--project-name", "neu_zeit_" + slot]
    run(*command, *args, env=env)


def objects(config):
    import oci

    signer = oci.auth.signers.InstancePrincipalsSecurityTokenSigner()
    return oci.object_storage.ObjectStorageClient(
        {"region": config["region"]}, signer=signer
    )


def fetch(config, name, limit):
    response = objects(config).get_object(
        config["namespace"], config["artifacts"], name
    )
    if int(response.headers["content-length"]) > limit:
        raise RuntimeError("Object exceeds deployment size limit")
    return response.data.content


def assigned(text):
    """Names an env file already assigns, whatever their values."""
    return {
        line.split("=", 1)[0].strip()
        for line in text.splitlines()
        if "=" in line and not line.lstrip().startswith("#")
    }


def add_missing(path, values):
    """Appends unassigned names only. Existing lines, values and secrets stay as they are."""
    text = path.read_text() if path.exists() else ""
    present = assigned(text)
    missing = {k: v for k, v in values.items() if k not in present}
    if missing:
        if text and not text.endswith("\n"):
            text += "\n"
        # Compose keeps single-quoted values literal, including $, # and spaces.
        write(path, text + "".join(f"{k}='{v}'\n" for k, v in missing.items()))
    return present | missing.keys()


def configure_application(config):
    bootstrap = json.loads(fetch(config, "bootstrap/application.json", 8192))
    password, secret, hostname = (
        bootstrap["database_password"],
        bootstrap["secret_key_base"],
        bootstrap["hostname"],
    )
    # Installations created before API tokens existed get one generated here.
    token = bootstrap.get("api_token") or secrets.token_hex(32)
    if (
        not re.fullmatch(r"[0-9a-f]{64}", password)
        or not re.fullmatch(r"[0-9a-f]{128}", secret)
        or not re.fullmatch(r"[0-9-]+\.sslip\.io", hostname)
        or not re.fullmatch(r"[0-9a-f]{64}", token)
    ):
        raise RuntimeError("Invalid initial application configuration")
    # The controller replaces this object on every deploy with what the operator set.
    settings = json.loads(fetch(config, "settings/sign-in.json", 8192))
    if not set(settings) <= set(SETTINGS) or not all(
        isinstance(v, str) and re.fullmatch(VALUE, v) for v in settings.values()
    ):
        raise RuntimeError("Invalid sign-in settings")
    names = add_missing(
        ROOT / "application.env",
        {
            "DATABASE_URL": "ecto://postgres:" + password + "@10.42.0.20/neu_zeit",
            "SECRET_KEY_BASE": secret,
            "PHX_HOST": hostname,
            "API_TOKEN": token,
            **settings,
        },
    )
    if not (ROOT / "hostname").exists():
        write(ROOT / "hostname", hostname)
    # Without an administrator address nobody could sign in to the new release.
    if "ADMIN_EMAIL" not in names:
        raise RuntimeError("ADMIN_EMAIL is missing from the application environment")


def initialize(config):
    if config["role"] == "application":
        configure_application(config)
        return
    path = ROOT / "database.env"
    if not path.exists():
        settings = json.loads(fetch(config, "bootstrap/database.json", 8192))
        password = settings["database_password"]
        if not re.fullmatch(r"[0-9a-f]{64}", password):
            raise RuntimeError("Invalid initial database password")
        write(path, "POSTGRES_PASSWORD=" + password + "\n")
    if (ROOT / "database-ready").exists() and not (
        ROOT / "database/PG_VERSION"
    ).exists():
        raise RuntimeError(
            "Database data is missing; refusing to initialize an empty replacement"
        )
    (ROOT / "database").mkdir(exist_ok=True)
    compose("database", "up", "-d", "--wait", "--wait-timeout", "180")
    (ROOT / "database-ready").touch()
    run("systemctl", "enable", "--now", "neu-zeit-backup.timer")


def check_database():
    if (
        not (ROOT / "database-ready").exists()
        or not (ROOT / "database/PG_VERSION").exists()
    ):
        raise RuntimeError("Database data is missing; refusing an empty replacement")
    compose(
        "database",
        "exec",
        "-T",
        "database",
        "pg_isready",
        "-U",
        "postgres",
        "-d",
        "neu_zeit",
    )


def caddyfile(hostname, slot, revision):
    port = 4001 if slot == "blue" else 4002
    return f"""{hostname} {{
  handle /__deployment {{
    rewrite * /health
    reverse_proxy 127.0.0.1:{port} {{
      header_down X-Deployment {revision}
    }}
  }}
  handle {{
    reverse_proxy 127.0.0.1:{port}
  }}
}}
"""


def activate(config_text):
    directory = ROOT / "proxy"
    directory.mkdir(exist_ok=True)
    write(directory / "Caddyfile", config_text)
    compose("proxy", "up", "-d")
    compose(
        "proxy",
        "exec",
        "-T",
        "caddy",
        "caddy",
        "reload",
        "--config",
        "/etc/caddy/Caddyfile",
    )


def https_ready(hostname, revision):
    import time

    for _ in range(60):
        try:
            with urllib.request.urlopen(
                "https://" + hostname + "/__deployment", timeout=5
            ) as response:
                if (
                    response.status == 200
                    and response.headers.get("X-Deployment") == revision
                ):
                    return
        except (OSError, TimeoutError):
            pass
        time.sleep(5)
    raise RuntimeError("HTTPS verification failed")


def unpack(archive, directory):
    with tarfile.open(archive, "r:gz") as source:
        members = source.getmembers()
        if sum(m.size for m in members) > 1024**3:
            raise RuntimeError("Expanded source exceeds 1 GiB")
        for member in members:
            if (
                not (member.isfile() or member.isdir())
                or Path(member.name).is_absolute()
                or ".." in Path(member.name).parts
            ):
                raise RuntimeError("Unsafe path in source archive")
        # Extract only regular files/directories. Ignore archive ownership and special permission bits.
        for member in members:
            target = directory / member.name
            if member.isdir():
                target.mkdir(parents=True, exist_ok=True)
            else:
                target.parent.mkdir(parents=True, exist_ok=True)
                with (
                    source.extractfile(member) as incoming,
                    target.open("wb") as output,
                ):
                    shutil.copyfileobj(incoming, output)
                target.chmod(member.mode & 0o777)


def deploy(config, revision, digest):
    if not re.fullmatch(SHA, revision) or not re.fullmatch(r"[0-9a-f]{64}", digest):
        raise RuntimeError("Expected a commit SHA and archive checksum")
    if not (ROOT / "application.env").exists():
        raise RuntimeError("Initialize the application configuration first")
    current_path = ROOT / "current.json"
    current = json.loads(current_path.read_text()) if current_path.exists() else None
    # Containers read the environment when they start, so a changed file needs
    # a new container even for the same revision.
    environment = hashlib.sha256((ROOT / "application.env").read_bytes()).hexdigest()
    if (
        current
        and current["revision"] == revision
        and current.get("environment") == environment
    ):
        https_ready((ROOT / "hostname").read_text(), revision)
        return
    slot = "green" if current and current["slot"] == "blue" else "blue"
    hostname = (ROOT / "hostname").read_text()
    # Only the inactive application slot is disposable; no database operations occur here.
    compose("application", "down", "--remove-orphans", slot=slot, revision=revision)
    with tempfile.TemporaryDirectory(dir=ROOT, prefix="build-") as temporary:
        directory = Path(temporary)
        archive = fetch(config, "releases/" + revision + ".tar.gz", MAX_ARCHIVE)
        if hashlib.sha256(archive).hexdigest() != digest:
            raise RuntimeError("Source archive checksum does not match")
        (directory / "source.tar.gz").write_bytes(archive)
        source = directory / "source"
        source.mkdir()
        unpack(directory / "source.tar.gz", source)
        run(
            "docker",
            "build",
            "--target",
            "production",
            "-t",
            "neu_zeit:" + revision,
            str(source),
        )
    try:
        compose("application", "run", "--rm", "migrate", slot=slot, revision=revision)
        compose(
            "application",
            "up",
            "-d",
            "--wait",
            "--wait-timeout",
            "180",
            "application",
            slot=slot,
            revision=revision,
        )
        activate(caddyfile(hostname, slot, revision))
        https_ready(hostname, revision)
    except Exception:
        if current:
            activate(caddyfile(hostname, current["slot"], current["revision"]))
        else:
            compose("proxy", "down")
        compose("application", "down", slot=slot, revision=revision)
        raise
    write(
        current_path,
        json.dumps({"slot": slot, "revision": revision, "environment": environment}),
    )
    # Keep the previous image for rollback, but release its container's memory.
    if current:
        compose(
            "application", "stop", slot=current["slot"], revision=current["revision"]
        )
    run("docker", "builder", "prune", "--force", "--keep-storage", "2GB")
    # Images older than the current and previous release are removed explicitly.
    result = subprocess.run(
        ["docker", "image", "ls", "neu_zeit", "--format", "{{.Tag}}"],
        capture_output=True,
        text=True,
        check=True,
    )
    keep = {revision, current["revision"] if current else revision}
    for tag in result.stdout.splitlines():
        if re.fullmatch(SHA, tag) and tag not in keep:
            run("docker", "image", "rm", "neu_zeit:" + tag)


def backup(config):
    check_database()
    with tempfile.TemporaryFile() as dump:
        run(
            "docker",
            "compose",
            "-f",
            str(ROOT / "compose.database.yaml"),
            "exec",
            "-T",
            "database",
            "pg_dump",
            "-U",
            "postgres",
            "-d",
            "neu_zeit",
            "-Fc",
            output=dump,
        )
        size = dump.tell()
        if not 0 < size <= MAX_BACKUP:
            raise RuntimeError("Backup exceeds the 1 GiB limit; no object was uploaded")
        dump.seek(0)
        # Seven fixed names put a hard bound on automatic backup storage.
        day = datetime.datetime.now(datetime.UTC).weekday()
        objects(config).put_object(
            config["namespace"],
            config["backups"],
            f"day-{day}.dump",
            dump,
            content_length=size,
        )


def console(config, tool):
    if tool == "psql" and config["role"] == "database":
        command = [
            "docker",
            "compose",
            "-f",
            str(ROOT / "compose.database.yaml"),
            "exec",
            "database",
            "psql",
            "-U",
            "postgres",
            "-d",
            "neu_zeit",
        ]
    elif tool in ("iex", "sign-in-link") and config["role"] == "application":
        current = json.loads((ROOT / "current.json").read_text())
        container = subprocess.run(
            [
                "docker",
                "ps",
                "-q",
                "--filter",
                "label=com.docker.compose.project=neu_zeit_" + current["slot"],
                "--filter",
                "label=com.docker.compose.service=application",
            ],
            capture_output=True,
            text=True,
            check=True,
        ).stdout.strip()
        if not container or "\n" in container:
            raise RuntimeError("Expected one running application container")
        command = (
            ["docker", "exec", "-it", container, "/app/bin/neu_zeit", "remote"]
            if tool == "iex"
            # The link is a credential, so it goes to the operator's terminal only.
            else ["docker", "exec", container, "/app/bin/sign-in-link"]
        )
    else:
        raise RuntimeError("Unsupported console for this host")
    os.execvp(command[0], command)


def main():
    os.umask(0o077)
    config = json.loads((ROOT / "config.json").read_text())
    if sys.argv[1:2] == ["console"] and len(sys.argv) == 3:
        console(config, sys.argv[2])
        return
    with (ROOT / "operation.lock").open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        command, *arguments = sys.argv[1:]
        (ROOT / "operation.log").write_text("")
        if command == "init" and not arguments:
            initialize(config)
        elif command == "check" and not arguments and config["role"] == "database":
            check_database()
        elif (
            command == "deploy"
            and len(arguments) == 2
            and config["role"] == "application"
        ):
            deploy(config, *arguments)
        elif command == "backup" and not arguments and config["role"] == "database":
            backup(config)
        else:
            raise RuntimeError("Unsupported operation for this host")
    print("NeuZeit operation completed")


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        # Never echo SDK errors, subprocess output, or environment values containing secrets.
        print(
            "NeuZeit operation failed ("
            + type(error).__name__
            + "); see the root-only operation log",
            file=sys.stderr,
        )
        sys.exit(1)
