local test = require "integration_test"
local zigbee_test_utils = require "integration_test.zigbee_test_utils"
local data_types = require "st.zigbee.data_types"
local buf = require "st.buf"
local zcl = require "st.zigbee.zcl"
local report_attr = require "st.zigbee.zcl.global_commands.report_attribute"
local read_attr_response = require "st.zigbee.zcl.global_commands.read_attribute_response"
local write_attr_response = require "st.zigbee.zcl.global_commands.write_attribute_response"
local default_response = require "st.zigbee.zcl.global_commands.default_response"
local messages = require "st.zigbee.messages"

local constants = require "aqara_p100.constants"
local settings = require "aqara_p100.settings"
local diagnostics = require "aqara_p100.diagnostics"
local zigbee = require "aqara_p100.zigbee"

local profile = {
  name = "P100 SDK test profile",
  components = {
    {
      id = "main",
      capabilities = {},
      categories = {}
    }
  }
}

local function make_device(model, clusters, extra_endpoints)
  local endpoints = {
    [1] = {
      id = 1,
      manufacturer = "Aqara",
      model = model or constants.MODEL,
      server_clusters = clusters or constants.CAPTURE_CLUSTERS
    }
  }
  for endpoint, definition in pairs(extra_endpoints or {}) do
    endpoints[endpoint] = definition
  end
  return test.mock_device.build_test_zigbee_device({
    profile = profile,
    zigbee_endpoints = endpoints
  })
end

local contact_device = make_device()
local telemetry_device = make_device()
local firmware_device = make_device()
local door_lock_device = make_device()
local reset_device = make_device()
local analog_device = make_device(constants.MODEL, constants.CAPTURE_CLUSTERS, {
  [2] = {
    id = 2,
    manufacturer = "Aqara",
    model = constants.MODEL,
    server_clusters = { 0x000C }
  }
})

zigbee_test_utils.prepare_zigbee_env_info()

local function test_init()
  test.mock_device.add_test_device(contact_device)
  test.mock_device.add_test_device(telemetry_device)
  test.mock_device.add_test_device(firmware_device)
  test.mock_device.add_test_device(door_lock_device)
  test.mock_device.add_test_device(reset_device)
  test.mock_device.add_test_device(analog_device)
end

test.set_test_init_function(test_init)

test.register_coroutine_test(
  "passive lifecycle and global contact report dispatch",
  function()
    test.socket.device_lifecycle:__queue_receive({ contact_device.id, "added" })
    test.wait_for_events()
    contact_device:expect_metadata_update({ provisioning_state = "PROVISIONED" })
    test.socket.device_lifecycle:__queue_receive({ contact_device.id, "doConfigure" })
    test.wait_for_events()

    local attr_report = {
      { 0x0000, data_types.Boolean.ID, false }
    }
    test.socket.zigbee:__queue_receive({
      contact_device.id,
      zigbee_test_utils.build_attribute_report(contact_device, 0x0006, attr_report)
    })
    test.wait_for_events()

    local saved = contact_device:get_field(constants.FIELD.PERSISTED)
    assert(saved ~= nil, "report should persist the diagnostic snapshot")
    local summary = diagnostics.summary(saved.diagnostics)
    assert(summary.last_message.cluster == 0x0006)
    assert(summary.last_message.command == 0x0A)
    assert(summary.last_record.attribute == 0x0000)
    assert(summary.last_record.classification == "contact")
    assert(saved.engine.mode.mode == 3)
    -- No Zigbee sends are expected from added, doConfigure or passive reports.
  end
)

test.register_coroutine_test(
  "manufacturer-specific multi-attribute telemetry dispatch",
  function()
    local payload = "\x17\x21\x06\x0B\x18\x20\x64"
    local attr_report = {
      { 0x00F7, data_types.OctetString.ID, payload },
      { 0x010C, data_types.Uint8.ID, 5 }
    }
    test.socket.zigbee:__queue_receive({
      telemetry_device.id,
      zigbee_test_utils.build_attribute_report(telemetry_device, 0xFCC0,
        attr_report, constants.MANUFACTURER_CODE)
    })
    test.wait_for_events()

    local saved = telemetry_device:get_field(constants.FIELD.PERSISTED)
    assert(saved ~= nil)
    local summary = diagnostics.summary(saved.diagnostics)
    assert(summary.last_message.cluster == 0xFCC0)
    assert(summary.last_message.manufacturer_code == constants.MANUFACTURER_CODE)
    assert(summary.last_telemetry.status == "complete")
    assert(summary.last_telemetry.percent == 100)
    assert(summary.last_telemetry.millivolts == 2822)
    assert(saved.engine.config.durable.entries.sensitivity.observed_value == 5)
    -- No writes, reads, binds or reporting configuration are expected.
  end
)

test.register_coroutine_test(
  "Door Lock action, endpoint 2 Analog Input, FFF0 and 00FC are captured", function()
    local action = {
      { 0x0055, data_types.Uint16.ID, 2 }
    }
    test.socket.zigbee:__queue_receive({
      door_lock_device.id,
      zigbee_test_utils.build_attribute_report(door_lock_device, 0x0101, action)
    })
    test.wait_for_events()
    local door_saved = door_lock_device:get_field(constants.FIELD.PERSISTED)
    assert(door_saved.diagnostics.last_record.cluster == 0x0101)
    assert(door_saved.diagnostics.last_record.attribute == 0x0055)
    assert(door_saved.diagnostics.last_record.classification == "action")

    local analog = {
      { 0x0055, data_types.Uint16.ID, 123 }
    }
    local analog_report = zigbee_test_utils.build_attribute_report(
      analog_device, 0x000C, analog):from_endpoint(2)
    test.socket.zigbee:__queue_receive({ analog_device.id, analog_report })
    test.wait_for_events()
    local analog_saved = analog_device:get_field(constants.FIELD.PERSISTED)
    assert(analog_saved.diagnostics.last_record.endpoint == 2)
    assert(analog_saved.diagnostics.last_record.cluster == 0x000C)
    assert(analog_saved.diagnostics.last_record.classification == "ignored")

    local reset = {
      { 0xFFF0, data_types.OctetString.ID,
        "\xAA\x10\x05\x41\x87\x01\x01\x10\x00" }
    }
    test.socket.zigbee:__queue_receive({
      reset_device.id,
      zigbee_test_utils.build_attribute_report(reset_device, 0x0000, reset)
    })
    test.wait_for_events()
    local reset_saved = reset_device:get_field(constants.FIELD.PERSISTED)
    assert(reset_saved.diagnostics.reset_request_count == 1)

    local prevent_leave = {
      { 0x00FC, data_types.Boolean.ID, false }
    }
    test.socket.zigbee:__queue_receive({
      reset_device.id,
      zigbee_test_utils.build_attribute_report(reset_device, 0xFCC0,
        prevent_leave, constants.MANUFACTURER_CODE)
    })
    test.wait_for_events()
    reset_saved = reset_device:get_field(constants.FIELD.PERSISTED)
    assert(reset_saved.diagnostics.record_counts["FCC0/00FC"] == 1)
    -- FFF0 is observed only. 00FC is recorded only; neither sends a write.
  end
)

test.register_coroutine_test(
  "Basic firmware identifiers are captured without serial-like data",
  function()
    local attr_report = {
      { 0x0001, data_types.Uint8.ID, 21 },
      { 0x0002, data_types.Uint8.ID, 3 },
      { 0x0003, data_types.Uint8.ID, 1 },
      { 0x0004, data_types.CharString.ID, "Aqara" },
      { 0x0005, data_types.CharString.ID, constants.MODEL },
      { 0x0006, data_types.CharString.ID, "20260206" },
      { 0x4000, data_types.CharString.ID, "0.0.0_0024" }
    }
    test.socket.zigbee:__queue_receive({
      firmware_device.id,
      zigbee_test_utils.build_attribute_report(firmware_device, 0x0000, attr_report)
    })
    test.wait_for_events()

    local saved = firmware_device:get_field(constants.FIELD.PERSISTED)
    local firmware = diagnostics.summary(saved.diagnostics).firmware
    assert(firmware.application_version == 21)
    assert(firmware.stack_version == 3)
    assert(firmware.hardware_version == 1)
    assert(firmware.manufacturer_name == "Aqara")
    assert(firmware.model_identifier == constants.MODEL)
    assert(firmware.date_code == "20260206")
    assert(firmware.software_build_id == "0.0.0_0024")
  end
)

local function make_rx(cluster, command, zcl_body, frame_control, manufacturer_code, endpoint)
  local frame_ctrl = zcl.FrameCtrl.deserialize(buf.Reader(string.char(frame_control)))
  return {
    address_header = {
      src_endpoint = data_types.Uint8(endpoint or 1),
      cluster = data_types.Uint16(cluster)
    },
    body = {
      zcl_header = {
        frame_ctrl = frame_ctrl,
        mfg_code = manufacturer_code and data_types.Uint16(manufacturer_code) or nil,
        seqno = data_types.Uint8(0x55),
        cmd = data_types.Uint8(command)
      },
      zcl_body = zcl_body
    }
  }
end

test.register_coroutine_test(
  "global read/write/default response handlers consume official SDK bodies",
  function()
    local template = require "driver_template"
    local read = read_attr_response.ReadAttributeResponse.deserialize(
      buf.Reader("\\x16\\x01\\x00\\x20\\x05"))
    local read_rx = make_rx(0xFCC0, 0x01, read, 0x08)
    template.zigbee_handlers.global[0xFCC0][0x01](nil, telemetry_device, read_rx)
    test.wait_for_events()
    local saved = telemetry_device:get_field(constants.FIELD.PERSISTED)
    assert(saved.diagnostics.last_record.attribute == 0x0116)
    assert(saved.diagnostics.last_record.classification == "setting")
    assert(saved.engine.config.durable.entries.deviceMode.observed_value == 5)

    local read_error = read_attr_response.ReadAttributeResponse.deserialize(
      buf.Reader("\\x16\\x01\\x86"))
    local read_error_rx = make_rx(0xFCC0, 0x01, read_error, 0x08)
    template.zigbee_handlers.global[0xFCC0][0x01](nil, telemetry_device, read_error_rx)
    test.wait_for_events()
    saved = telemetry_device:get_field(constants.FIELD.PERSISTED)
    assert(saved.diagnostics.last_record.attribute == 0x0116)
    assert(saved.diagnostics.last_record.status == 0x86)
    assert(saved.diagnostics.last_record.data_type == nil)
    assert(saved.diagnostics.last_record.classification == "ignored")

    local write = write_attr_response.WriteAttributeResponse.deserialize(buf.Reader("\\x00"))
    local write_rx = make_rx(0xFCC0, 0x04, write, 0x08)
    template.zigbee_handlers.global[0xFCC0][0x04](nil, telemetry_device, write_rx)
    test.wait_for_events()
    saved = telemetry_device:get_field(constants.FIELD.PERSISTED)
    assert(saved.diagnostics.last_response.command == 0x04)
    assert(saved.diagnostics.last_response.result == "unmatched")
    assert(saved.diagnostics.last_response.manufacturer_unflagged == true)

    local default = default_response.DefaultResponse.deserialize(buf.Reader("\\x02\\x00"))
    local default_rx = make_rx(0xFCC0, 0x0B, default, 0x08)
    template.zigbee_handlers.global[0xFCC0][0x0B](nil, telemetry_device, default_rx)
    test.wait_for_events()
    saved = telemetry_device:get_field(constants.FIELD.PERSISTED)
    assert(saved.diagnostics.last_response.command == 0x0B)
    assert(saved.diagnostics.last_response.result == "unmatched")
  end
)

test.register_test(
  "SDK parses report, read response, write response and default response bodies",
  function()
    local report = report_attr.ReportAttribute.deserialize(
      buf.Reader("\xF2\x01\x39\x00\x00\x48\x41"))
    local report_rx = make_rx(0xFCC0, 0x0A, report, 0x0C, 0x115F)
    local report_meta = assert(zigbee.message_meta(report_rx))
    assert(report_meta.direction == "server_to_client")
    assert(report_meta.manufacturer == 0x115F)
    local normalized_float = zigbee.normalize_attribute(report_meta, 0x0A, report.attr_records[1])
    assert(normalized_float.attribute == 0x01F2)
    assert(normalized_float.dtype == 0x39)
    assert(type(normalized_float.value) == "number")
    assert(math.abs(normalized_float.value - 12.5) < 0.0001)

    local read = read_attr_response.ReadAttributeResponse.deserialize(
      buf.Reader("\x16\x01\x00\x20\x05"))
    local read_rx = make_rx(0xFCC0, 0x01, read, 0x08)
    local read_meta = assert(zigbee.message_meta(read_rx))
    assert(read_meta.manufacturer == false)
    local normalized_read = zigbee.normalize_attribute(read_meta, 0x01, read.attr_records[1])
    assert(normalized_read.status == 0)
    assert(normalized_read.attribute == 0x0116)
    assert(normalized_read.value == 5)

    local write_success = write_attr_response.WriteAttributeResponse.deserialize(buf.Reader("\x00"))
    local write_rx = make_rx(0xFCC0, 0x04, write_success, 0x08)
    local normalized_write = assert(zigbee.normalize_response(write_rx))
    assert(#normalized_write.records == 1)
    assert(normalized_write.records[1].status == 0)
    assert(normalized_write.records[1].attribute == nil)

    local write_error = write_attr_response.WriteAttributeResponse.deserialize(
      buf.Reader("\x84\x16\x01"))
    local error_rx = make_rx(0xFCC0, 0x04, write_error, 0x08)
    local normalized_error = assert(zigbee.normalize_response(error_rx))
    assert(normalized_error.records[1].status == 0x84)
    assert(normalized_error.records[1].attribute == 0x0116)

    local default = default_response.DefaultResponse.deserialize(buf.Reader("\x02\x00"))
    local default_rx = make_rx(0xFCC0, 0x0B, default, 0x08)
    local normalized_default = assert(zigbee.normalize_response(default_rx))
    assert(normalized_default.original_command == 0x02)
    assert(normalized_default.status == 0)

    local missing_code = make_rx(0xFCC0, 0x04, write_success, 0x0C)
    assert(zigbee.message_meta(missing_code).manufacturer == nil)
    assert(zigbee.message_meta(missing_code).manufacturer_flag == true)
    local wrong_code = make_rx(0xFCC0, 0x04, write_success, 0x0C, 0x1234)
    assert(zigbee.message_meta(wrong_code).manufacturer == 0x1234)

    local template = require "driver_template"
    for _, cluster in ipairs(constants.CAPTURE_CLUSTERS) do
      for _, command in ipairs(constants.GLOBAL_COMMANDS) do
        assert(type(template.zigbee_handlers.global[cluster][command]) == "function",
          string.format("missing global handler %04X/%02X", cluster, command))
      end
    end
  end
)

test.register_test(
  "manufacturer-specific setting writes use official SDK builder and serialize",
  function()
    local item = assert(settings.encode("deviceMode", 5))
    local message = assert(zigbee.build_write(contact_device, item))
    assert(message.address_header.cluster.value == 0xFCC0)
    assert(message.address_header.dest_endpoint.value == 1)
    local body = message.body.zcl_body or message.body
    local header = message.body.zcl_header
    assert(header.frame_ctrl:is_mfg_specific_set())
    assert(header.frame_ctrl.value == 0x04)
    assert(header.mfg_code.value == 0x115F)
    assert(header.cmd.value == 0x02)
    assert(#body.attr_records == 1)
    assert(body.attr_records[1].attr_id.value == 0x0116)
    assert(body.attr_records[1].data_type.value == 0x20)
    assert(body.attr_records[1].data.value == 5)
    local sequence = zigbee.sequence(message)
    assert(type(sequence) == "number" and sequence >= 0 and sequence <= 255)

    local serialized = message:serialize()
    assert(type(serialized) == "string" and #serialized > 0)
    local parsed = messages.ZigbeeMessageTx.deserialize(buf.Reader(serialized))
    local parsed_body = parsed.body.zcl_body or parsed.body
    assert(parsed.address_header.cluster.value == 0xFCC0)
    assert(parsed.address_header.dest_endpoint.value == 1)
    assert(parsed.body.zcl_header.frame_ctrl:is_mfg_specific_set())
    assert(parsed.body.zcl_header.frame_ctrl.value == 0x04)
    assert(parsed.body.zcl_header.mfg_code.value == 0x115F)
    assert(parsed.body.zcl_header.cmd.value == 0x02)
    assert(parsed_body.attr_records[1].attr_id.value == 0x0116)
    assert(parsed_body.attr_records[1].data.value == 5)

    local read_message = assert(zigbee.build_read(
      contact_device, 0xFCC0, 0x0116, constants.MANUFACTURER_CODE, 1))
    local read_header = read_message.body.zcl_header
    local read_body = read_message.body.zcl_body or read_message.body
    assert(read_message.address_header.cluster.value == 0xFCC0)
    assert(read_message.address_header.dest_endpoint.value == 1)
    assert(read_header.frame_ctrl:is_mfg_specific_set())
    assert(read_header.frame_ctrl.value == 0x04)
    assert(read_header.mfg_code.value == 0x115F)
    assert(read_header.cmd.value == 0x00)
    assert(read_body.attr_ids[1].value == 0x0116)

    local bool_item = assert(settings.encode("movementDetection", false))
    local bool_message = assert(zigbee.build_write(contact_device, bool_item))
    local bool_body = bool_message.body.zcl_body or bool_message.body
    assert(bool_body.attr_records[1].data_type.value == 0x10)
    assert(bool_body.attr_records[1].data.value == false)

    local interval_item = assert(settings.encode("reportInterval", 300))
    local interval_message = assert(zigbee.build_write(contact_device, interval_item))
    local interval_body = interval_message.body.zcl_body or interval_message.body
    assert(interval_body.attr_records[1].data_type.value == 0x23)
    assert(interval_body.attr_records[1].data.value == 300)
  end
)

test.run_registered_tests()
