"""Loads a lambdas/*/handler.py or spark/*.py module by file path rather
than via sys.path + import, since several lambda directories each contain
a file literally named handler.py — sys.path-based imports would collide
on the name. importlib.util keeps each test file's import unambiguous."""

import importlib.util
import pathlib

REPO_ROOT = pathlib.Path(__file__).resolve().parents[2]


def load_module(name: str, relative_path: str):
    path = REPO_ROOT / relative_path
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module
