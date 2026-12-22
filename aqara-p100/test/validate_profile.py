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
FORBIDDEN = {"motionSensor", "threeAxis", "switch", "lock"}

profile = yaml.safe_load((ROOT / "profiles" / f"{PROFILE_NAME}.yml").read_text())
fingerprints = yaml.safe_load((ROOT / "fingerprints.yml").read_text())
assert profile["name"] == PROFILE_NAME
entries = fingerprints["zigbeeManufacturer"]
assert {(entry["manufacturer"], entry["model"]) for entry in entries} == {
    ("Aqara", "lumi.vibration.agl002"),
    ("LUMI", "lumi.vibration.agl002"),
}
for entry in entries:
    assert entry["id"] == f'{entry["manufacturer"]}/{entry["model"]}'
    assert entry["deviceProfileName"] == PROFILE_NAME
components = {component["id"]: component for component in profile["components"]}
assert "main" in components
capabilities = {
    capability["id"]
    for capability in components["main"]["capabilities"]
}
assert {"battery", "voltageMeasurement", "contactSensor", "button", "accelerationSensor"} <= capabilities
assert profile["components"][0]["capabilities"][0]["id"] == "contactSensor", (
    "contactSensor must be first so the generated device card presents contact state"
)
assert {f"{NAMESPACE}.{name}" for name in EXPECTED} <= capabilities
assert not (capabilities & FORBIDDEN), f"unsafe/unqualified capability present: {capabilities & FORBIDDEN}"
# Firmware version display. The driver only sends the version: it must stay out
# of the supported capability list and of the profile-currency requirement.
assert "firmwareUpdate" in capabilities, "firmwareUpdate (firmware version display) missing"
driver_template = (ROOT / "src" / "driver_template.lua").read_text()
assert "capabilities.firmwareUpdate" not in driver_template
constants_source = (ROOT / "src" / "aqara_p100" / "constants.lua").read_text()
required_block = constants_source.split("REQUIRED_PROFILE_CAPABILITIES", 1)[1].split("}", 1)[0]
assert "firmwareUpdate" not in required_block, (
    "firmwareUpdate must not gate profile currency or trigger profile migration"
)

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
retry_command = configuration["commands"]["retryPending"]
assert retry_command["name"] == "retryPending"
assert retry_command.get("arguments", []) == []

preference_items = profile.get("preferences", [])
preferences = {item["name"]: item for item in preference_items}
expected_preferences = {
    "deviceMode", "doorWindowType", "sensitivity", "reportInterval",
    "orientationDetection", "movementDetection", "fallDetection",
    "vibrationDetection", "tripleTapDetection",
}
assert set(preferences) == expected_preferences | {
    "verboseDiagnostics", "experimentalAcceleration", "commissioningPolicy",
    "timeResponsePolicy", "experimentalRequestWake", "connectivityProbe",
}
assert preferences["commissioningPolicy"]["definition"]["default"] == "native"
assert preferences["timeResponsePolicy"]["definition"]["default"] == "observe"
assert preferences["experimentalRequestWake"]["definition"]["default"] is False
assert preferences["connectivityProbe"]["definition"]["default"] == "mode"
assert preferences["experimentalAcceleration"]["preferenceType"] == "boolean"
assert preferences["experimentalAcceleration"]["definition"]["default"] is False
assert preferences["verboseDiagnostics"]["preferenceType"] == "boolean"
assert preferences["verboseDiagnostics"]["definition"]["default"] is False
for name in expected_preferences - {"reportInterval"}:
    preference = preferences[name]
    assert preference["preferenceType"] == "enumeration", name
    assert preference["definition"]["default"] == "preserve", name
    assert "preserve" in preference["definition"]["options"], name
# SmartThings packaging rejected a 38-character enumeration label with
# HTTP 422 SizeError (definition.options.value, maximum 36).
# Check every enumeration, not only the current hardware preferences.
for name, preference in preferences.items():
    if preference["preferenceType"] == "enumeration":
        for key, label in preference["definition"]["options"].items():
            assert isinstance(label, str), (name, key, "option label must be a string")
            assert len(label) <= 36, (name, key, len(label), "option label exceeds 36 characters")
report_interval = preferences["reportInterval"]
assert report_interval["preferenceType"] == "integer"
assert report_interval["definition"]["minimum"] == 0
assert report_interval["definition"]["maximum"] == 300
assert report_interval["definition"]["default"] == 0

configuration_presentation = json.loads(
    (ROOT / "presentations" / "aqaraP100Configuration.json").read_text()
)
assert len(configuration_presentation["detailView"]) == 11
guidance = configuration["attributes"]["calibrationGuidance"]
assert guidance["schema"]["properties"]["value"]["type"] == "string"
assert "setter" not in guidance and guidance["enumCommands"] == []
assert any(item.get("displayType") == "state" and
           item.get("state", {}).get("label") == "{{calibrationGuidance.value}}"
           for item in configuration_presentation["detailView"])
# No remote calibration command/intent exists in the alpha runtime.
assert set(configuration["commands"]) == {
    "confirmOperatingMode", "retryPending", "startContactReportingExperiment",
    "startActionReportingExperiment", "requestModeRead", "armResetExperiment",
    "cancelResetExperiment",
}
for path in (ROOT / "src").rglob("*.lua"):
    if "test" not in path.relative_to(ROOT / "src").parts:
        assert "0x0270" not in path.read_text().lower(), (path, "remote calibration must not reach runtime")
for name in ("armResetExperiment", "cancelResetExperiment"):
    assert configuration["commands"][name] == {"name": name, "arguments": []}
assert configuration["commands"]["requestModeRead"] == {"name": "requestModeRead", "arguments": []}
mode_layout = configuration_presentation["detailView"][0]["list"]
assert set(mode_layout) == {"command", "state"}
assert mode_layout["command"]["name"] == "confirmOperatingMode"
assert mode_layout["state"]["value"] == "operatingMode.value"
status_view = next(item for item in configuration_presentation["detailView"]
                   if item.get("displayType") == "state"
                   and item.get("state", {}).get("label") == "{{configurationStatus.value}}")
assert status_view
retry_view = next(item for item in configuration_presentation["detailView"]
                  if item.get("displayType") == "pushButton")
assert retry_view["pushButton"]["command"] == "retryPending"
h34_commands = {
    item.get("pushButton", {}).get("command")
    for item in configuration_presentation["detailView"]
    if item.get("displayType") == "pushButton"
}
assert "startContactReportingExperiment" in h34_commands
assert "startActionReportingExperiment" in h34_commands
assert "requestModeRead" in h34_commands
assert {"armResetExperiment", "cancelResetExperiment"} <= h34_commands
assert configuration_presentation["automation"]["actions"] == []

registration_script = (ROOT / "scripts" / "register_capabilities.sh").read_text()
assert "--capability-version 1 -j" in registration_script
assert "SMARTTHINGS_ORGANIZATION_ID" not in registration_script
for mutation in (":create", ":update", ":delete", "capabilities:namespaces:create"):
    assert mutation not in registration_script, mutation

print("Aqara P100 profile, custom capability definitions and read-only verification script validated")
