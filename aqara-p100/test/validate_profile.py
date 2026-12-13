#!/usr/bin/env python3
"""Static contract checks for the P100 profile and account-level capabilities."""
from __future__ import annotations

import json
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[1]
NAMESPACE = "oceancircle09600"
PROFILE_NAME = "aqara-p100-comprehensive"
EXPECTED = {
    "aqaraP100Action",
    "aqaraP100Orientation",
    "aqaraP100Posture",
    "aqaraP100AdvancedMeasurements",
    "aqaraP100Configuration",
    "aqaraP100Diagnostics",
}
FORBIDDEN = {"motionSensor", "accelerationSensor", "threeAxis", "switch", "lock"}

profile = yaml.safe_load((ROOT / "profiles" / f"{PROFILE_NAME}.yml").read_text())
fingerprints = yaml.safe_load((ROOT / "fingerprints.yml").read_text())
assert profile["name"] == PROFILE_NAME
assert fingerprints["zigbeeManufacturer"][0]["deviceProfileName"] == PROFILE_NAME
components = {component["id"]: component for component in profile["components"]}
assert "main" in components
capabilities = {
    capability["id"]
    for capability in components["main"]["capabilities"]
}
assert {"battery", "voltageMeasurement", "contactSensor", "button"} <= capabilities
assert profile["components"][0]["capabilities"][0]["id"] == "contactSensor", (
    "contactSensor must be first so the generated device card presents contact state"
)
assert {f"{NAMESPACE}.{name}" for name in EXPECTED} <= capabilities
assert not (capabilities & FORBIDDEN), f"unsafe/unqualified capability present: {capabilities & FORBIDDEN}"

for name in EXPECTED:
    definition_path = ROOT / "capabilities" / f"{name}.json"
    presentation_path = ROOT / "presentations" / f"{name}.json"
    definition = json.loads(definition_path.read_text())
    presentation = json.loads(presentation_path.read_text())
    assert definition["name"], name
    assert isinstance(definition.get("attributes"), dict), name
    assert presentation["id"] == f"{NAMESPACE}.{name}", name
    assert presentation["version"] == 1, name
    package_definition = yaml.safe_load(
        (ROOT / "capabilities" / f"{name}.yaml").read_text()
    )
    assert package_definition["id"] == f"{NAMESPACE}.{name}", name
    assert package_definition["version"] == 1, name
    assert package_definition["status"] == "proposed", name
    assert package_definition["attributes"] == definition["attributes"], name
    assert package_definition.get("commands", {}) == definition.get("commands", {}), name
    for index, item in enumerate(presentation.get("detailView", [])):
        if item.get("displayType") == "list":
            layout = item.get("list")
            assert isinstance(layout, dict), (name, index, "missing detail list")
            assert set(layout) <= {"command", "state"}, (name, index, set(layout))
            assert layout, (name, index, "empty detail list")
            if "command" in layout:
                command_view = layout["command"]
                assert isinstance(command_view.get("name"), str), (name, index, "command name")
                assert isinstance(command_view.get("alternatives"), list), (name, index, "command alternatives")
            if "state" in layout:
                state_view = layout["state"]
                assert isinstance(state_view.get("value"), str), (name, index, "state value")
                assert state_view.get("valueType") in {"string", "number", "integer", "boolean"}, (
                    name, index, "state valueType"
                )
                assert isinstance(state_view.get("alternatives"), list), (
                    name, index, "state alternatives"
                )
        elif item.get("displayType") == "state":
            assert isinstance(item.get("state"), dict), (name, index, "missing state layout")
            assert "list" not in item, (name, index, "state layout must not retain list")
    for attribute, spec in definition["attributes"].items():
        schema = spec["schema"]
        assert schema["type"] == "object", (name, attribute)
        assert "value" in schema["required"], (name, attribute)
        assert schema["properties"]["value"]["type"] in {"string", "number", "boolean"}

configuration = json.loads(
    (ROOT / "capabilities" / "aqaraP100Configuration.json").read_text()
)
command = configuration["commands"]["confirmOperatingMode"]
assert command["name"] == "confirmOperatingMode"
assert command["arguments"][0]["name"] == "mode"
assert command["arguments"][0]["schema"]["enum"] == ["doorWindow", "object"]

configuration_presentation = json.loads(
    (ROOT / "presentations" / "aqaraP100Configuration.json").read_text()
)
assert len(configuration_presentation["detailView"]) == 3
mode_layout = configuration_presentation["detailView"][0]["list"]
assert set(mode_layout) == {"command", "state"}
assert mode_layout["command"]["name"] == "confirmOperatingMode"
assert mode_layout["state"]["value"] == "operatingMode.value"

registration_script = (ROOT / "scripts" / "register_capabilities.sh").read_text()
assert "--namespace \"$NS\"" in registration_script
assert "SMARTTHINGS_ORGANIZATION_ID" not in registration_script
assert "capabilities:presentation:update" not in registration_script
assert "capabilities:update" not in registration_script

print("Aqara P100 profile, custom capability definitions and safe registration script validated")
