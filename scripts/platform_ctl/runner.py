"""Subprocess execution, logging, retry, and prerequisite helpers."""
from __future__ import annotations

import logging
import shutil
import subprocess
import time
from collections.abc import Callable, Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import TypeVar

T = TypeVar("T")
logger = logging.getLogger("platform_ctl")


class PlatformError(RuntimeError):
    """Domain error raised when an orchestration step fails."""


@dataclass(frozen=True)
class CommandResult:
    args: tuple[str, ...]
    returncode: int
    stdout: str
    stderr: str

    @property
    def combined_output(self) -> str:
        return "\n".join(part for part in (self.stdout.strip(), self.stderr.strip()) if part)


def configure_logging(verbose: bool = False) -> None:
    level = logging.DEBUG if verbose else logging.INFO
    logging.basicConfig(
        level=level,
        format="%(levelname)s: %(message)s",
        force=True,
    )


def run_command(
    args: Sequence[str],
    *,
    cwd: Path | None = None,
    input_text: str | None = None,
    env: dict[str, str] | None = None,
    check: bool = True,
    capture: bool = True,
    timeout: int | None = None,
    description: str | None = None,
) -> CommandResult:
    """Execute an external command safely without invoking a shell."""
    cmd = tuple(str(a) for a in args)
    label = description or " ".join(cmd[:4])
    logger.debug("Running: %s", " ".join(cmd))
    try:
        proc = subprocess.run(
            cmd,
            cwd=str(cwd) if cwd else None,
            input=input_text,
            env=env,
            text=True,
            capture_output=capture,
            timeout=timeout,
            check=False,
        )
    except FileNotFoundError as exc:
        raise PlatformError(f"Required executable not found: {cmd[0]}") from exc
    except subprocess.TimeoutExpired as exc:
        raise PlatformError(f"Command timed out ({label})") from exc

    result = CommandResult(
        args=cmd,
        returncode=proc.returncode,
        stdout=proc.stdout or "" if capture else "",
        stderr=proc.stderr or "" if capture else "",
    )
    if check and result.returncode != 0:
        detail = result.combined_output
        suffix = f"\n{detail}" if detail else ""
        raise PlatformError(f"Command failed ({label}, exit {result.returncode}){suffix}")
    return result


def require_commands(names: Sequence[str]) -> dict[str, str]:
    """Ensure all required CLI tools are available in PATH."""
    resolved: dict[str, str] = {}
    missing: list[str] = []
    for name in names:
        path = shutil.which(name)
        if path is None:
            missing.append(name)
        else:
            resolved[name] = path
            logger.info("  [OK] %s : %s", name, path)
    if missing:
        raise PlatformError(
            "Missing required command(s): " + ", ".join(missing)
        )
    return resolved


def check_docker_engine() -> str:
    """Verify the Docker daemon is reachable and return its server version."""
    result = run_command(
        ["docker", "version", "--format", "{{.Server.Version}}"],
        check=False,
        description="check Docker daemon",
    )
    version = result.stdout.strip()
    if result.returncode != 0 or not version:
        raise PlatformError(
            "Docker is installed but its daemon is unavailable. "
            "Start Docker Engine and verify your user can access it."
        )
    logger.info("  [OK] Docker Engine %s", version)
    return version


def check_docker_compose() -> None:
    """Verify Docker Compose v2 plugin is available."""
    run_command(
        ["docker", "compose", "version"],
        description="check Docker Compose v2",
    )
    logger.info("  [OK] Docker Compose v2 available")


def retry_until(
    action: Callable[[], T],
    *,
    predicate: Callable[[T], bool] = bool,
    attempts: int = 30,
    delay_seconds: float = 2.0,
    description: str = "operation",
) -> T:
    """Retry a callable until predicate(result) holds or attempts are exhausted."""
    last_error: Exception | None = None
    last_result: T | None = None
    for attempt in range(1, attempts + 1):
        try:
            last_result = action()
            if predicate(last_result):
                return last_result
        except Exception as exc:
            last_error = exc
        if attempt < attempts:
            time.sleep(delay_seconds)
    if last_error is not None:
        raise PlatformError(f"Timed out waiting for {description}: {last_error}") from last_error
    raise PlatformError(f"Timed out waiting for {description} after {attempts} attempts")


def kubectl(
    *args: str,
    context: str | None = None,
    input_text: str | None = None,
    check: bool = True,
    capture: bool = True,
    timeout: int | None = None,
) -> CommandResult:
    """Run kubectl with optional context scoping."""
    cmd: list[str] = ["kubectl"]
    if context:
        cmd.extend(["--context", context])
    cmd.extend(args)
    return run_command(
        cmd,
        input_text=input_text,
        check=check,
        capture=capture,
        timeout=timeout,
        description=f"kubectl {' '.join(args[:3])}",
    )
