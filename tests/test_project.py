"""Checks on the project setup itself (PLAN.md Milestone 0)."""

import sys

import app.core


def test_runs_on_python_3_12() -> None:
    assert sys.version_info[:2] == (3, 12)


def test_app_package_is_importable_from_the_repo_root() -> None:
    assert app.core.__name__ == "app.core"
