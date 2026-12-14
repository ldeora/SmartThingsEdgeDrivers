"""Shared layout for the current offline user documentation and Windows kit.

Explicit inclusion avoids dragging obsolete development/history into a user
download. Keep links relative to the project root and preserve image paths.
"""
from pathlib import Path

USER_DOCS = (
    "SECURITY.md",
    "docs/install-windows.md",
    "docs/install-linux.md",
    "docs/smartthings.md",
    "docs/upgrade.md",
    "docs/troubleshooting.md",
    "docs/testing.md",
    "docs/raspberry-pi-pilot.md",
    "docs/THIRD-PARTY-NOTICES.md",
    "docs/images/windows-setup/01-welcome.png",
    "docs/images/windows-setup/02-hub-address.png",
    "docs/images/windows-setup/02-hub-local-network-option.png",
    "docs/images/windows-setup/02-hub-retained-address.png",
    "docs/images/windows-setup/02-upgrade.png",
    "docs/images/windows-setup/03-power-enabled.png",
    "docs/images/windows-setup/03-power-monitoring-only.png",
    "docs/images/windows-setup/04-connect.png",
)


def notes_path(version: str) -> str:
    return f"docs/release-notes/v{version}.md"


def docs_paths(version: str) -> tuple[str, ...]:
    return (*USER_DOCS, notes_path(version), "README.md", "CHANGELOG.md",
            "docs/development.md", "docs/reference/architecture.md",
            "docs/reference/protocol.md", "docs/reference/linux-installer.md",
            "docs/images/architecture.svg",
            "LICENSE", "release.json", "linux-installer/THIRD-PARTY-NOTICES.txt",
            "linux-installer/THIRD-PARTY-NOTICES-arm64.txt")


def validate_inputs(root: Path, paths: tuple[str, ...]) -> None:
    for name in paths:
        path = root / name
        if not path.is_file() or path.is_symlink():
            raise ValueError(f"Missing or symlinked documentation input: {name}")
