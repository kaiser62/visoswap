"""Stub of the installed `google-colab-cli` package: only what vs_colab_adopt.ADOPT_SRC imports.

The real package is a third-party dependency; the launcher must be testable without it, so the
adoption child is pointed at this package instead (PYTHONPATH). Shapes mirror colab_cli 0.8.0:
Accelerator is a str enum, AssignmentVariant/Shape are int enums, SessionState is a pydantic model.
"""
