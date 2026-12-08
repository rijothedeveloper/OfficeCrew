"""Checks on the project setup itself (PLAN.md Milestone 0)."""

import importlib
import sys
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]

# The repository layout in CLAUDE.md.
APP_PACKAGES = [
    "api",
    "core",
    "engine",
    "scheduling",
    "tools",
    "retrieval",
    "copilot",
    "learning",
    "workers",
    "connectors",
    "llm",
    "db",
]
OTHER_FOLDERS = [
    "db/migrations",
    "web",
    "widget",
    "tests/unit",
    "tests/integration",
    "tests/rehearsals",
    "evals",
    "infra/bootstrap",
    "infra/modules/app",
    "infra/envs/staging",
    "infra/envs/prod",
    ".github/workflows",
    "docs",
]


def test_runs_on_python_3_12() -> None:
    assert sys.version_info[:2] == (3, 12)


@pytest.mark.parametrize("name", APP_PACKAGES)
def test_app_package_is_importable_from_the_repo_root(name: str) -> None:
    module = importlib.import_module(f"app.{name}")
    # A folder without __init__.py would still import, as a namespace package with no file.
    assert module.__file__ == str(REPO_ROOT / "app" / name / "__init__.py")


@pytest.mark.parametrize("folder", OTHER_FOLDERS)
def test_layout_folder_exists(folder: str) -> None:
    assert (REPO_ROOT / folder).is_dir()
