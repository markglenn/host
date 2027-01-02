#!/usr/bin/env python3
"""Runs an app of the catalog as Homeyard would, to try it.

    try_app.py up <id> [--from <git ref>]   start it, or update what runs
    try_app.py up <id> --folders            with a folder for each that users can pick
    try_app.py recreate <id>                new containers with the same data
    try_app.py logs <id>
    try_app.py down <id>                    delete everything of it

It only touches the Compose project try-<id>, and the images it downloaded itself.
"""

import argparse
import hashlib
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path

import yaml

# The catalog is next to the repository of Homeyard, unless HOMEYARD_CATALOG says otherwise
ROOT = Path(
    os.environ.get("HOMEYARD_CATALOG") or Path(__file__).resolve().parents[5] / "homeyard-catalog"
).resolve()
# An app that crashes often does so in the first seconds
WATCH = 10


def run(*command, check=True, **options):
    result = subprocess.run(command, capture_output=True, text=True, **options)
    if check and result.returncode:
        sys.exit(f"{' '.join(map(str, command))}\n{result.stderr.strip() or result.stdout.strip()}")
    return result


def port_of(app, compose):
    """A free port, or the app's own one when it uses the network of this machine."""
    if yaml.safe_load(compose)["services"]["server"].get("network_mode") != "host":
        return free_port()
    with socket.socket() as sock:
        if sock.connect_ex(("127.0.0.1", app["port"])) == 0:
            sys.exit(f"Port {app['port']} is taken, and {app['name']} can't use another one")
    print(f"It uses the network of this machine, so others can open it on port {app['port']}")
    return app["port"]


def free_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


class Trial:
    def __init__(self, app_id):
        if not re.fullmatch(r"[a-z0-9][a-z0-9-]*", app_id):
            sys.exit("This isn't the id of an app")
        self.id = app_id
        self.project = f"try-{app_id}"
        self.dir = Path(tempfile.gettempdir()) / f"homeyard-catalog-{os.getuid()}" / app_id
        self.state_file = self.dir / "state.json"
        self.state = json.loads(self.state_file.read_text()) if self.state_file.exists() else None

    def save(self):
        self.dir.mkdir(parents=True, exist_ok=True, mode=0o700)
        self.state_file.write_text(json.dumps(self.state))

    def variables(self):
        # In the form that Homeyard makes them, and the same every time
        def secret(purpose):
            return hashlib.sha256(f"try:{self.id}:{purpose}".encode()).hexdigest()

        # Homeyard never runs apps as root
        uid, gid = os.getuid() or 1000, os.getgid() or 1000
        return {
            "APP_BIND": "127.0.0.1",
            "APP_PORT": str(self.state["port"]),
            "APP_TIMEZONE": "Etc/UTC",
            "APP_UID": str(uid),
            "APP_GID": str(gid),
            "APP_PASSWORD": secret("password")[:24],
            "APP_SECRET": secret("secret"),
        }

    def compose(self, *args, **options):
        # Without the other variables of this shell, which Homeyard doesn't have either
        keep = ("PATH", "HOME", "DOCKER_HOST", "DOCKER_CONTEXT", "DOCKER_CONFIG")
        env = {key: os.environ[key] for key in keep if key in os.environ}
        file = self.dir / "docker-compose.yml"
        command = ["docker", "compose", "--project-name", self.project, "--file", str(file)]
        return run(*command, *args, env=env | self.variables(), **options)

    def containers(self):
        label = f"label=com.docker.compose.project={self.project}"
        ids = run("docker", "ps", "--all", "--quiet", "--filter", label).stdout.split()
        return json.loads(run("docker", "inspect", *ids).stdout) if ids else []

    def problem(self):
        for container in self.containers():
            state = container["State"]
            name = container["Config"]["Labels"]["com.docker.compose.service"]
            if container["RestartCount"] or state["Status"] in ("restarting", "dead"):
                return f"{name} keeps stopping"
            if state["Status"] == "exited" and state["ExitCode"]:
                return f"{name} stopped with {state['ExitCode']}"
        return None

    def answer(self):
        """The status of the first page, or None while there is none."""

        class NoRedirect(urllib.request.HTTPRedirectHandler):
            def redirect_request(self, *_args):
                return None

        opener = urllib.request.build_opener(NoRedirect)
        try:
            return opener.open(f"http://127.0.0.1:{self.state['port']}/", timeout=5).status
        except urllib.error.HTTPError as error:
            return error.code
        except OSError:
            return None

    def files(self, ref):
        if not ref:
            source = ROOT / "apps" / self.id
            return [(source / name).read_text() for name in ("app.yml", "docker-compose.yml")]
        return [
            run("git", "-C", ROOT, "show", f"{ref}:apps/{self.id}/{name}").stdout
            for name in ("app.yml", "docker-compose.yml")
        ]

    def connect(self, app, compose):
        """Mounts a folder of this machine for each of the `folders`, as Homeyard does."""
        compose = yaml.safe_load(compose)
        server = compose["services"]["server"]
        volumes = server.get("volumes") or []
        for folder in app.get("folders") or []:
            path = folder["path"]
            source = self.dir / "folders" / path.strip("/").replace("/", "-")
            source.mkdir(parents=True, exist_ok=True)
            volumes = [v for v in volumes if isinstance(v, dict) or v.split(":")[1] != path]
            volumes.append(
                {
                    "type": "bind",
                    "source": str(source),
                    "target": path,
                    "read_only": folder.get("read_only", False),
                    "bind": {"create_host_path": False},
                }
            )
        server["volumes"] = volumes
        return yaml.safe_dump(compose, sort_keys=False)

    def up(self, ref, timeout, folders):
        if not (ROOT / "apps").is_dir():
            sys.exit(f"The catalog isn't in {ROOT}. Set HOMEYARD_CATALOG to where it is")
        manifest, compose = self.files(ref)
        app = yaml.safe_load(manifest)
        if self.state is None:
            if self.containers():
                sys.exit(f"There already is a project {self.project} that isn't from this script")
            self.state = {"port": port_of(app, compose), "images": [], "folders": folders}
        elif folders and not self.state.get("folders"):
            sys.exit("It already keeps its data in volumes. Use down first")
        self.save()
        if self.state.get("folders"):
            compose = self.connect(app, compose)
        (self.dir / "docker-compose.yml").write_text(compose)

        # Remembered before downloading, so that `down` also works after a failure
        images = self.compose("config", "--images").stdout.split()
        # This one deletes the files in the folders
        for image in images + (["busybox:1.37"] if self.state.get("folders") else []):
            if run("docker", "image", "inspect", image, check=False).returncode:
                self.state["images"] = sorted({*self.state["images"], image})
        self.save()
        print(f"Downloading {app['name']} {app['version']}…", flush=True)
        self.compose("pull", "--quiet")
        self.start(app, timeout)

    def start(self, app, timeout):
        started = time.monotonic()
        # This waits for health checks that others depend on, so a failure isn't the end yet
        result = self.compose("up", "--detach", "--remove-orphans", check=False)
        if result.returncode:
            self.fail(result.stderr.strip())

        while (status := self.answer()) is None or status >= 500:
            if problem := self.problem():
                self.fail(problem)
            if time.monotonic() - started > timeout:
                self.fail(f"no page after {timeout} seconds, the last status was {status}")
            time.sleep(1)
        seconds = round(time.monotonic() - started)

        time.sleep(WATCH)
        if problem := self.problem():
            self.fail(problem)

        print(f"It runs on http://127.0.0.1:{self.state['port']}/ and answers with {status}")
        print(f"It took {seconds} seconds to start")
        if login := app.get("login"):
            password = login["password"]
            for name, value in self.variables().items():
                password = password.replace(f"${{{name}}}", value)
            print(f"Sign in with {login.get('username') or 'only the password'}: {password}")
        self.report()

    def report(self):
        containers = self.containers()
        ids = [container["Id"] for container in containers]
        memory = run(
            "docker", "stats", "--no-stream", "--no-trunc", "--format", "{{.ID}} {{.MemUsage}}", *ids
        ).stdout  # fmt: skip
        memory = dict(line.split(" ", 1) for line in memory.splitlines())
        for container in containers:
            state = container["State"]
            health = state.get("Health", {}).get("Status", "no health check")
            used = memory.get(container["Id"], "").split(" / ")[0]
            size = json.loads(run("docker", "image", "inspect", container["Image"]).stdout)[0]["Size"]
            print(
                f"  {container['Config']['Labels']['com.docker.compose.service']}: "
                f"{state['Status']}, {health}, {used} memory, image of {size / 1e6:.0f} MB"
            )
            # Data outside of the volumes in the file is lost in an update
            for mount in container["Mounts"]:
                if mount["Type"] == "volume" and re.fullmatch(r"[0-9a-f]{64}", mount["Name"]):
                    print(f"    WARNING: {mount['Destination']} isn't in a named volume")

        if self.state.get("folders"):
            for folder in sorted((self.dir / "folders").iterdir()):
                if not os.access(folder, os.R_OK | os.X_OK):
                    owner = folder.stat()
                    print(f"  {folder}: closed to others by {owner.st_uid}:{owner.st_gid}")
                    continue
                owners = {f"{f.stat().st_uid}:{f.stat().st_gid}" for f in folder.iterdir()}
                print(f"  {folder}: files of {', '.join(sorted(owners)) or 'nobody, as it is empty'}")

    def fail(self, message):
        print(self.compose("logs", "--tail", "40", "--no-color", check=False).stdout)
        sys.exit(f"FAILED: {message}. Use logs to see more, and down to clean up")

    def recreate(self, timeout):
        self.compose("down", "--remove-orphans")
        self.start(yaml.safe_load(self.files(None)[0]), timeout)

    def down(self):
        self.compose("down", "--volumes", "--remove-orphans")
        # Volumes of an older version that aren't in the file anymore
        label = f"label=com.docker.compose.project={self.project}"
        volumes = run("docker", "volume", "ls", "--quiet", "--filter", label).stdout.split()
        if volumes:
            run("docker", "volume", "rm", *volumes)
        folders = self.dir / "folders"
        if folders.exists():
            # Files of root can only be deleted by root
            run(
                "docker", "run", "--rm", "--volume", f"{folders}:/folders", "busybox:1.37",
                "find", "/folders", "-mindepth", "1", "-delete",
            )  # fmt: skip
        for image in self.state["images"]:
            # Fails for one that something else has started to use, which is fine
            run("docker", "image", "rm", image, check=False)
        shutil.rmtree(self.dir)
        print(f"Deleted {self.project}, its data, and the images it downloaded")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawTextHelpFormatter)
    parser.add_argument("command", choices=["up", "recreate", "logs", "down"])
    parser.add_argument("id")
    parser.add_argument("--from", dest="ref", help="use the definition of this git ref")
    parser.add_argument("--folders", action="store_true", help="connect folders of this machine")
    parser.add_argument("--timeout", type=int, default=180, help="seconds to wait for a page")
    args = parser.parse_args()

    trial = Trial(args.id)
    if args.command != "up" and trial.state is None:
        sys.exit(f"{args.id} wasn't started with this script")
    if args.command == "up":
        trial.up(args.ref, args.timeout, args.folders)
    elif args.command == "recreate":
        trial.recreate(args.timeout)
    elif args.command == "logs":
        print(trial.compose("logs", "--tail", "200", "--no-color").stdout)
    else:
        trial.down()


main()
