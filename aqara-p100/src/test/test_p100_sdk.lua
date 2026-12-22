local test = require "integration_test"
local zigbee_test_utils = require "integration_test.zigbee_test_utils"
local capabilities = require "st.capabilities"
local mock_capability_channel = require "integration_test.mock_capability_channel"
local st_json = require "st.json"
local data_types = require "st.zigbee.data_types"
local cluster_base = require "st.zigbee.cluster_base"
local device_management = require "st.zigbee.device_management"
local buf = require "st.buf"
local zcl = require "st.zigbee.zcl"
local report_attr = require "st.zigbee.zcl.global_commands.report_attribute"
local read_attr_response = require "st.zigbee.zcl.global_commands.read_attribute_response"
local write_attr_response = require "st.zigbee.zcl.global_commands.write_attribute_response"
local default_response = require "st.zigbee.zcl.global_commands.default_response"
local configure_reporting_response =
  require "st.zigbee.zcl.global_commands.configure_reporting_response"

local constants = require "aqara_p100.constants"
local settings = require "aqara_p100.settings"
local diagnostics = require "aqara_p100.diagnostics"
local zigbee = require "aqara_p100.zigbee"
local lifecycle = require "aqara_p100.lifecycle"
local engine = require "aqara_p100.engine"
local event_adapter = require "aqara_p100.event_adapter"
local reporting_experiment = require "aqara_p100.reporting_experiment"
local join_reporting = require "aqara_p100.join_reporting"

-- Load the exact package capability definitions and seed the SDK mock channel
-- with their real schemas. This validates events through the APIv22 runtime,
-- rather than accepting them through placeholder constructors alone.
for _, capability_id in ipairs(constants.CUSTOM_CAPABILITIES) do
  local capability_name = capability_id:match("%.([^%.]+)$")
  test.add_package_capability(capability_name .. ".yaml")
end

local function seed_custom_capability_schema(capability_id)
  local capability = assert(capabilities[capability_id], capability_id)
  local definition = {
    id = capability.ID,
    name = capability.NAME,
    version = capability.version or 1,
    attributes = {},
    commands = {}
  }
  for attribute, value in pairs(capability) do
    if attribute ~= "commands" and type(value) == "table" and value.schema ~= nil then
      local spec = { schema = value.schema }
      if value.enumCommands ~= nil then spec.enumCommands = value.enumCommands end
      if value.setter ~= nil then spec.setter = value.setter end
      definition.attributes[attribute] = spec
    end
  end
  for command_name, command in pairs(capability.commands or {}) do
    definition.commands[command_name] = {
      name = command.NAME or command_name,
      arguments = command.arg_list or {}
    }
  end
  mock_capability_channel:__load_capability_definition(
    capability_id, 1, st_json.encode(definition))
end

for _, capability_id in ipairs(constants.CUSTOM_CAPABILITIES) do
  seed_custom_capability_schema(capability_id)
end

local profile = {
  id = "prior-p100-profile",
  name = "P100 prior profile",
  components = {
    main = {
      id = "main",
      capabilities = {
        [capabilities.switch.ID] = { id = capabilities.switch.ID }
      },
      categories = {}
    }
  }
}

local comprehensive_profile = {
  id = constants.PROFILE_NAME,
  name = constants.PROFILE_NAME,
  components = {
    main = {
      id = "main",
      capabilities = {},
      categories = {}
    }
  }
}
for _, capability_id in ipairs(constants.REQUIRED_PROFILE_CAPABILITIES) do
  comprehensive_profile.components.main.capabilities[capability_id] = {
    id = capability_id
  }
end
-- Mirrors the shipped profile: firmware version on the Information page.
comprehensive_profile.components.main.capabilities[capabilities.firmwareUpdate.ID] = {
  id = capabilities.firmwareUpdate.ID
}

local function make_device(device_profile)
  return test.mock_device.build_test_zigbee_device({
    profile = device_profile or profile,
    zigbee_endpoints = {
      [1] = {
        id = 1,
        manufacturer = constants.MANUFACTURER,
        model = constants.MODEL,
        server_clusters = constants.CAPTURE_CLUSTERS
      },
      [2] = {
        id = 2,
        manufacturer = constants.MANUFACTURER,
        model = constants.MODEL,
        server_clusters = { 0x000C }
      }
    }
  })
end

local p100_device
local schema_device

local function incoming_report(device, cluster, records, manufacturer, endpoint)
  local message = zigbee_test_utils.build_attribute_report(
    device, cluster, records, manufacturer)
  if endpoint then message:from_endpoint(endpoint) end
  -- Mock endpoints advertise these clusters as servers. For an incoming
  -- server-to-client report, set the ZCL direction bit explicitly; the SDK
  -- helper's default header leaves it clear.
  message.body.zcl_header.frame_ctrl:set_direction_client()
  return message
end

zigbee_test_utils.prepare_zigbee_env_info()

local function test_init()
  package.loaded["driver_template"] = nil
  p100_device = make_device(profile)
  test.mock_device.add_test_device(p100_device)
end

test.set_test_init_function(test_init)

local function make_rx(cluster, command, zcl_body, frame_control, manufacturer_code, endpoint)
  local header_bytes = string.char(frame_control)
  if frame_control == 0x0C then
    local code = manufacturer_code or 0
    header_bytes = header_bytes .. string.char(code & 0xFF, (code >> 8) & 0xFF)
  end
  header_bytes = header_bytes .. string.char(0x55, command)
  local header = zcl.ZclHeader.deserialize(buf.Reader(header_bytes))
  if frame_control == 0x0C and manufacturer_code == nil then
    -- Model an SDK object whose manufacturer flag is visible but code is not.
    header.mfg_code = nil
  end
  return {
    address_header = {
      src_endpoint = data_types.Uint8(endpoint or 1),
      cluster = data_types.Uint16(cluster)
    },
    body = {
      zcl_header = header,
      zcl_body = zcl_body
    }
  }
end

local function check_sdk_parsers_and_handler_registration()
  local registered_template = require "driver_template"
  assert(type(registered_template.zigbee_handlers.fallback) == "function")
  -- The driver only sends the version. firmwareUpdate is never a listed driver
  -- capability and never required for profile currency.
  for _, supported in ipairs(registered_template.supported_capabilities) do
    assert(supported.ID ~= capabilities.firmwareUpdate.ID)
  end
  for _, required in ipairs(constants.REQUIRED_PROFILE_CAPABILITIES) do
    assert(required ~= capabilities.firmwareUpdate.ID)
  end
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
  assert(read_meta.direction == "server_to_client")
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

  local reporting_success =
    configure_reporting_response.ConfigureReportingResponse.deserialize(buf.Reader("\x00"))
  local reporting_success_rx = make_rx(0x0006, 0x07, reporting_success, 0x08)
  local normalized_reporting_success =
    assert(zigbee.normalize_reporting_response(reporting_success_rx))
  assert(normalized_reporting_success.global_status == 0)
  assert(normalized_reporting_success.cluster == 0x0006)
  assert(normalized_reporting_success.endpoint == 1)

  local reporting_error =
    configure_reporting_response.ConfigureReportingResponse.deserialize(
      buf.Reader("\x86\x00\x00\x00\x00\x00\x01\x00"))
  local reporting_error_rx = make_rx(0x0101, 0x07, reporting_error, 0x08)
  local normalized_reporting_error =
    assert(zigbee.normalize_reporting_response(reporting_error_rx))
  assert(normalized_reporting_error.records[1].status == 0x86)
  assert(normalized_reporting_error.records[1].direction == 0)
  assert(normalized_reporting_error.records[1].attribute == 0x0000)

  local contact_experiment = assert(zigbee.build_reporting_experiment(
    p100_device, zigbee_test_utils.mock_hub_eui, "contact"))
  assert(contact_experiment.bind:get_length() > 0)
  local contact_config = contact_experiment.configure
  assert(contact_config.address_header.cluster.value == 0x0006)
  assert(contact_config.address_header.dest_endpoint.value == 1)
  local contact_config_body = contact_config.body.zcl_body or contact_config.body
  local contact_record = contact_config_body.attr_config_records[1]
  assert(contact_record.attr_id.value == 0x0000)
  assert(contact_record.data_type.value == 0x10)
  assert(contact_record.minimum_reporting_interval.value == 0)
  assert(contact_record.maximum_reporting_interval.value == 0)
  assert(contact_record.reportable_change == nil)

  local action_experiment = assert(zigbee.build_reporting_experiment(
    p100_device, zigbee_test_utils.mock_hub_eui, "action"))
  assert(action_experiment.bind:get_length() > 0)
  local action_config = action_experiment.configure
  assert(not action_config.body.zcl_header.frame_ctrl:is_mfg_specific_set(),
    "retain unflagged outgoing Action reporting request pending physical evidence")
  assert(not contact_config.body.zcl_header.frame_ctrl:is_mfg_specific_set())
  assert(action_config.address_header.cluster.value == 0x0101)
  assert(action_config.address_header.dest_endpoint.value == 1)
  local action_config_body = action_config.body.zcl_body or action_config.body
  local action_record = action_config_body.attr_config_records[1]
  assert(action_record.attr_id.value == 0x0055)
  assert(action_record.data_type.value == 0x21)
  assert(action_record.minimum_reporting_interval.value == 0)
  assert(action_record.maximum_reporting_interval.value == 0)
  assert(action_record.reportable_change.value == 0)

  -- The actual SDK response objects must preserve direction, sequence,
  -- endpoints and typed Time attributes. Unsupported attributes have status only.
  local meta={cluster=0x000A,command=0,direction="client_to_server",manufacturer=false,
    frame_type=0,sequence=0x55,endpoint=2,destination_endpoint=1,
    profile=0x0104,destination_address=0,source_address=0x1234}
  local time_reply=assert(zigbee.build_time_response(meta,{0,2,5,0x4444},"utc",1704067200+1234))
  assert(time_reply.address_header.src_endpoint.value==1)
  assert(time_reply.address_header.dest_endpoint.value==2)
  assert(time_reply.address_header.dest_addr.value==0x1234)
  assert(time_reply.address_header.src_addr.value==0)
  assert(time_reply.address_header.cluster.value==0x000A)
  local time_header=time_reply.body.zcl_header
  assert(time_header.seqno.value==0x55 and time_header.cmd.value==1)
  assert(time_header.frame_ctrl:is_direction_set())
  assert(time_header.frame_ctrl:is_disable_default_response_set())
  assert(not time_header.frame_ctrl:is_mfg_specific_set())
  local time_body=time_reply.body.zcl_body or time_reply.body
  assert(#time_body.attr_records==4)
  assert(time_body.attr_records[1].attr_id.value==0)
  assert(time_body.attr_records[1].data_type.value==0xE2)
  assert(time_body.attr_records[1].data.value==757383634)
  assert(time_body.attr_records[2].data_type.value==0x2B)
  assert(time_body.attr_records[2].data.value==0 and time_body.attr_records[3].data.value==0)
  assert(time_body.attr_records[4].status.value==0x86)
  assert(time_reply:get_length()>0 and #time_reply:get_fields()>0)
  local basic_probe=assert(zigbee.build_connectivity_probe(p100_device,"basic"))
  assert(basic_probe.address_header.cluster.value==0 and basic_probe.address_header.dest_endpoint.value==1)
  assert(basic_probe.body.zcl_header.cmd.value==0)
  -- One Basic Read Attributes frame for the firmware identity: unflagged,
  -- global, client-to-server, endpoint 1, never 0x0001 (the Basic probe's).
  local identity_read=assert(zigbee.build_identity_read(p100_device))
  assert(identity_read.address_header.cluster.value==0)
  assert(identity_read.address_header.dest_endpoint.value==1)
  assert(identity_read.address_header.profile.value==0x0104)
  local identity_header=identity_read.body.zcl_header
  assert(identity_header.cmd.value==0)
  assert(not identity_header.frame_ctrl:is_mfg_specific_set())
  assert(not identity_header.frame_ctrl:is_cluster_specific_set())
  assert(not identity_header.frame_ctrl:is_direction_set())
  assert(identity_read.body.zcl_body:_serialize()=="\x00\x40\x06\x00\x02\x00\x03\x00")
  assert(identity_read:get_length()>0 and #identity_read:_serialize()>0)
  local identify_probe=assert(zigbee.build_connectivity_probe(p100_device,"identify"))
  assert(identify_probe.address_header.cluster.value==3 and identify_probe.address_header.dest_endpoint.value==1)
  assert(identify_probe.body.zcl_header.frame_ctrl:is_cluster_specific_set())
  assert(identify_probe.body.zcl_header.cmd.value==0)
  local identify_body=identify_probe.body.zcl_body or identify_probe.body
  assert(identify_body.identify_time.value==5)

  local missing_code = make_rx(0xFCC0, 0x04, write_success, 0x0C)
  local missing_meta = zigbee.message_meta(missing_code)
  assert(missing_meta.manufacturer == nil)
  assert(missing_meta.manufacturer_flag == true)
  local wrong_code = make_rx(0xFCC0, 0x04, write_success, 0x0C, 0x1234)
  assert(zigbee.message_meta(wrong_code).manufacturer == 0x1234)

  -- Sequence equality is diagnostic evidence only; it is not assumed to be
  -- the transaction identity until a real hub/P100 capture proves the echo.
  local sequence_diagnostics = diagnostics.new()
  diagnostics.observe_response(sequence_diagnostics, {
    command = 0x04, sequence = 0x77, manufacturer = 0x115F
  }, "acknowledged", { seq = 0x00 })
  local sequence_summary = diagnostics.summary(sequence_diagnostics).last_response
  assert(sequence_summary.response_sequence == 0x77)
  assert(sequence_summary.request_sequence_hint == 0x00)
  assert(sequence_summary.sequence_hint_match == false)

  local template = require "driver_template"
  for _, cluster in ipairs(constants.CAPTURE_CLUSTERS) do
    for _, command in ipairs(constants.GLOBAL_COMMANDS) do
      assert(type(template.zigbee_handlers.global[cluster][command]) == "function",
        string.format("missing global handler %04X/%02X", cluster, command))
    end
  end
end

test.register_coroutine_test(
  "Aqara P100 Step D1 SDK lifecycle, profile migration, capability schemas and message builders",
  function()
    local template = require "driver_template"

    -- Exercise the production doConfigure wrapper with real SDK-built Bind
    -- and Configure Reporting frames. The fake device asserts that each
    -- per-operation reservation is durable before device:send is reached.
    local pairing_driver = {
      environment_info = { hub_zigbee_eui = zigbee_test_utils.mock_hub_eui }
    }
    local pairing_messages = {}
    local pairing_device = { fields = {}, sent = {}, preferences = {commissioningPolicy="bindReport"} }
    function pairing_device:get_field(key) return self.fields[key] end
    function pairing_device:set_field(key, value, options) self.fields[key] = value end
    local identity_messages = {}
    function pairing_device:send(message)
      self.order = self.order or {}
      for _, identity in ipairs(identity_messages) do
        if message == identity then
          self.identity_sent = (self.identity_sent or 0) + 1
          self.order[#self.order + 1] = "identity"
          return
        end
      end
      self.order[#self.order + 1] = "ad05"
      local target, operation
      for _, target_name in ipairs({ "contact", "action" }) do
        local messages = pairing_messages[target_name]
        if messages then
          if message == messages.bind then target, operation = target_name, "bind"; break end
          if message == messages.configure then target, operation = target_name, "configure"; break end
        end
      end
      assert(target and operation, "unexpected pairing frame")
      local saved = assert(self:get_field(constants.FIELD.PERSISTED))
      local reservation = assert(saved.join_reporting.targets[target][operation])
      assert(reservation.status == "reserved",
        "pairing operation must be persisted before device:send")
      assert(saved.reporting_experiment.guard_until ~= nil,
        "H34 late-response guard must start before pairing sends")
      self.sent[#self.sent + 1] = message
    end

    local original_do_configure = lifecycle.do_configure
    local original_pairing_builder = zigbee.build_reporting_experiment
    local original_identity_builder = zigbee.build_identity_read
    local original_publish_diagnostics = event_adapter.publish_diagnostics
    local original_publish_configuration = event_adapter.publish_configuration
    local pairing_ok, pairing_error = pcall(function()
      lifecycle.do_configure = function() end
      event_adapter.publish_diagnostics = function() end
      event_adapter.publish_configuration = function() end
      zigbee.build_reporting_experiment = function(device, hub_eui, target, bind_sequence)
        assert(device ~= nil)
        assert(hub_eui == zigbee_test_utils.mock_hub_eui)
        local messages, reason = original_pairing_builder(
          p100_device, hub_eui, target, bind_sequence)
        assert(messages, reason)
        pairing_messages[target] = messages
        return messages
      end
      zigbee.build_identity_read = function(device)
        assert(device ~= nil)
        local message = assert(original_identity_builder(p100_device))
        identity_messages[#identity_messages + 1] = message
        return message
      end

      -- A fresh pairing reads identity and records a durable native baseline.
      local native_device = { fields={}, sent={}, get_field=pairing_device.get_field,
        set_field=pairing_device.set_field, send=pairing_device.send }
      template.lifecycle_handlers.doConfigure(pairing_driver, native_device)
      assert(#native_device.sent==0)
      -- Native still reads the firmware identity once (no setting/reporting change).
      assert(native_device.identity_sent==1)
      local native_runtime=lifecycle.get_state(native_device)
      assert(native_runtime.diagnostics.last_commissioning_policy.policy=="native")
      assert(native_runtime.join_reporting.started_at==nil)
      local native_saved=native_device:get_field(constants.FIELD.PERSISTED)
      assert(native_saved.diagnostics.last_commissioning_policy.policy=="native")
      assert(native_saved.diagnostics.identity_read.outcome=="submitted")
      assert(native_saved.diagnostics.identity_read.count==1)

      -- Feed the actual SDK ReadAttribute body through the registered Time
      -- handler. An ordinary incoming Time read must be observed, not answered.
      local read_attr = require "st.zigbee.zcl.global_commands.read_attribute"
      local time_rx = make_rx(0x000A, 0x00,
        read_attr.ReadAttribute.deserialize(buf.Reader("\x00\x00\x02\x00\x05\x00")), 0)
      time_rx.address_header.src_addr = data_types.Uint16(0x1234)
      time_rx.address_header.dest_addr = data_types.Uint16(0)
      time_rx.address_header.dest_endpoint = data_types.Uint8(1)
      time_rx.address_header.profile = data_types.Uint16(0x0104)
      template.zigbee_handlers.global[0x000A][0x00](pairing_driver, native_device, time_rx)
      assert(native_runtime.diagnostics.last_time_request.valid == true)
      assert(native_runtime.diagnostics.last_time_request.attributes == "0000,0002,0005")
      assert(native_runtime.diagnostics.last_time_request.outcome == "observed")
      assert(#native_device.sent == 0)
      native_device.preferences = { timeResponsePolicy = "utc" }
      function native_device:send(message)
        local saved = assert(self:get_field(constants.FIELD.PERSISTED))
        assert(saved.diagnostics.last_time_request.outcome == "reserved")
        assert(message.address_header.dest_addr.value == 0x1234)
        assert(message.body.zcl_header.frame_ctrl:is_direction_set())
        self.sent[#self.sent+1] = message
      end
      local original_time_now = zigbee.time_now
      zigbee.time_now = function() return 1704067200 + 1234 end
      local time_ok, time_error = pcall(template.zigbee_handlers.global[0x000A][0x00],
        pairing_driver, native_device, time_rx)
      zigbee.time_now = original_time_now
      assert(time_ok, time_error)
      assert(#native_device.sent == 1, native_runtime.diagnostics.last_time_request.outcome)
      assert(native_runtime.diagnostics.last_time_request.outcome == "submitted")

      -- Rejoining without deleting the SmartThings device card can invoke
      -- doConfigure without added/init; AD-05 must still run in that case.
      local rejoin_device = {
        fields = {}, sent = {}, preferences={commissioningPolicy="bindReport"},
        get_field = pairing_device.get_field,
        set_field = pairing_device.set_field,
        send = pairing_device.send
      }
      template.lifecycle_handlers.doConfigure(pairing_driver, rejoin_device)
      assert(#rejoin_device.sent == 4)
      assert(rejoin_device.identity_sent == 1 and rejoin_device.order[1] == "identity")

      -- Driver switching itself remains radio-passive.
      local switched_device = {
        fields = {}, sent = {},
        get_field = pairing_device.get_field,
        set_field = pairing_device.set_field,
        send = pairing_device.send
      }
      template.lifecycle_handlers.added(pairing_driver, switched_device)
      lifecycle.init(nil, switched_device)
      lifecycle.driver_switched(nil, switched_device)
      assert(#switched_device.sent == 0 and switched_device.identity_sent == nil)

      -- A normal first pairing also reaches doConfigure after added/init.
      template.lifecycle_handlers.added(pairing_driver, pairing_device)
      lifecycle.init(nil, pairing_device)
      template.lifecycle_handlers.doConfigure(pairing_driver, pairing_device)
      assert(#pairing_device.sent == 4)
      assert(pairing_device.sent[1] == pairing_messages.contact.bind)
      assert(pairing_device.sent[2] == pairing_messages.contact.configure)
      assert(pairing_device.sent[3] == pairing_messages.action.bind)
      assert(pairing_device.sent[4] == pairing_messages.action.configure)
      local pairing_saved = pairing_device:get_field(constants.FIELD.PERSISTED)
      for _, target in ipairs({ "contact", "action" }) do
        assert(pairing_saved.join_reporting.targets[target].bind.status == "sent")
        assert(pairing_saved.join_reporting.targets[target].configure.status == "sent")
      end

      -- Repeated doConfigure and a driver/runtime restart must never replay
      -- an attempted operation during the active commissioning cycle.
      template.lifecycle_handlers.doConfigure(pairing_driver, pairing_device)
      assert(#pairing_device.sent == 4)
      lifecycle.init(nil, pairing_device)
      lifecycle.driver_switched(nil, pairing_device)
      template.lifecycle_handlers.doConfigure(pairing_driver, pairing_device)
      assert(#pairing_device.sent == 4)
      assert(pairing_device.identity_sent == 1,
        "a duplicate doConfigure inside the guard must not repeat the identity read")

      local pairing_runtime = lifecycle.get_state(pairing_device)
      local contact_bind_sequence = zigbee.zdo_sequence(pairing_messages.contact.bind)
      local action_bind_sequence = zigbee.zdo_sequence(pairing_messages.action.bind)
      assert(type(contact_bind_sequence) == "number")
      assert(type(action_bind_sequence) == "number")
      assert(contact_bind_sequence ~= action_bind_sequence,
        "pairing Bind requests must have distinct ZDO sequence numbers")
      local contact_header = pairing_messages.contact.bind.body.zdo_header
      local action_header = pairing_messages.action.bind.body.zdo_header
      assert(contact_header.seqno.value == contact_bind_sequence)
      assert(action_header.seqno.value == action_bind_sequence)
      assert(contact_bind_sequence >= 1 and contact_bind_sequence <= 0xFF)
      assert(action_bind_sequence >= 1 and action_bind_sequence <= 0xFF)

      template.zigbee_handlers.zdo[0x8021](pairing_driver, pairing_device, {
        body = {
          zdo_header = { seqno = contact_bind_sequence },
          zdo_body = { status = 0 }
        }
      })
      assert(pairing_runtime.join_reporting.targets.contact.bind.response_status == 0)
      assert(pairing_runtime.diagnostics.last_bind_response.matched == true)
      template.zigbee_handlers.zdo[0x8021](pairing_driver, pairing_device, {
        body = {
          zdo_header = { seqno = action_bind_sequence },
          zdo_body = { status = 0 }
        }
      })
      assert(pairing_runtime.join_reporting.targets.action.bind.response_status == 0)
      assert(pairing_runtime.diagnostics.last_bind_response.matched == true)

      local pairing_configure_response =
        configure_reporting_response.ConfigureReportingResponse.deserialize(buf.Reader("\x00"))
      template.zigbee_handlers.global[0x0006][0x07](pairing_driver, pairing_device,
        make_rx(0x0006, 0x07, pairing_configure_response, 0x08))
      assert(pairing_runtime.join_reporting.targets.contact.configure.response_status == 0)
      assert(pairing_runtime.diagnostics.last_reporting_response.result == "pairing_acknowledged")
      template.zigbee_handlers.global[0x0101][0x07](pairing_driver,pairing_device,
        make_rx(0x0101,0x07,pairing_configure_response,0x0C,0x115F))
      assert(pairing_runtime.join_reporting.targets.action.configure.response_status==0)
      assert(pairing_runtime.diagnostics.last_reporting_response.manufacturer==0x115F)
      assert(pairing_runtime.engine.config.wake == nil,
        "pairing responses must not create an application wake")
      local h34_during_pairing_guard, h34_guard_reason = reporting_experiment.request(
        pairing_runtime.reporting_experiment, "contact",
        pairing_runtime.reporting_experiment.guard_started_at + 1)
      assert(h34_during_pairing_guard == nil)
      assert(h34_guard_reason == "H34 waiting for late response guard")

      -- The sensor's answer to the identity read: build ID recorded,
      -- unsupported date code kept as a status, no event, wake or send.
      local identity_response = read_attr_response.ReadAttributeResponse.deserialize(buf.Reader(
        "\x00\x40\x00\x42\x0A0.0.0_0025" .. "\x06\x00\x86"
        .. "\x02\x00\x00\x20\x02" .. "\x03\x00\x00\x20\x01"))
      template.zigbee_handlers.global[0x0000][0x01](pairing_driver, pairing_device,
        make_rx(0x0000, 0x01, identity_response, 0x08))
      local identity_state = pairing_runtime.diagnostics.identity_read
      assert(identity_state.statuses["4000"] == 0 and identity_state.statuses["0006"] == 0x86)
      assert(identity_state.statuses["0002"] == 0 and identity_state.statuses["0003"] == 0)
      assert(pairing_runtime.diagnostics.firmware.software_build_id == "0.0.0_0025")
      assert(pairing_runtime.diagnostics.firmware.stack_version == 2)
      assert(pairing_runtime.diagnostics.firmware.hardware_version == 1)
      local identity_text = diagnostics.describe_identity_read(pairing_runtime.diagnostics)
      assert(identity_text:find("SW build=0.0.0_0025", 1, true), identity_text)
      assert(identity_text:find("date=ZCL 0x86", 1, true), identity_text)
      assert(pairing_runtime.diagnostics.last_application_report_at == nil)
      assert(pairing_runtime.engine.config.wake == nil)
      assert(#pairing_device.sent == 4 and pairing_device.identity_sent == 1)
      local saved_identity = pairing_device:get_field(constants.FIELD.PERSISTED).diagnostics.identity_read
      assert(saved_identity.statuses["4000"] == 0)
      assert(saved_identity.values["4000"] == "0.0.0_0025" and saved_identity.values["0006"] == nil)
      assert(saved_identity.values["0002"] == 2 and saved_identity.values["0003"] == 1)
      assert(identity_text:find("last observed", 1, true))
      local foreign_response = read_attr_response.ReadAttributeResponse.deserialize(
        buf.Reader("\x00\x40\x00\x42\x0A0.0.0_9999"))
      template.zigbee_handlers.global[0x0000][0x01](pairing_driver, pairing_device,
        make_rx(0x0000, 0x01, foreign_response, 0x0C, 0x1234))
      assert(pairing_runtime.diagnostics.firmware.software_build_id == "0.0.0_0025")
      assert(diagnostics.describe_identity_read(pairing_runtime.diagnostics) == identity_text)

      -- A restart after a durable reservation marks that operation
      -- uncertain and does not replay it; unattempted operations may continue.
      local interrupted_device = {
        fields = {}, sent = {}, preferences={commissioningPolicy="bindReport"},
        get_field = pairing_device.get_field,
        set_field = pairing_device.set_field,
        send = pairing_device.send
      }
      local interrupted_runtime = lifecycle.get_state(interrupted_device)
      local interrupted_at = 1
      assert(join_reporting.begin(interrupted_runtime.join_reporting, interrupted_at))
      assert(join_reporting.reserve(interrupted_runtime.join_reporting,
        "contact", "bind", interrupted_at, 0x55))
      reporting_experiment.start_guard(interrupted_runtime.reporting_experiment, interrupted_at)
      diagnostics.observe_join_reporting(interrupted_runtime.diagnostics,
        "contact", "bind", "reserved", interrupted_at)
      lifecycle.persist(interrupted_device, interrupted_runtime)
      lifecycle.init(nil, interrupted_device)
      local recovered_runtime = lifecycle.get_state(interrupted_device)
      assert(join_reporting.operation(recovered_runtime.join_reporting,
        "contact", "bind").status == "send_uncertain")
      assert(recovered_runtime.diagnostics.join_reporting.contact.bind.status == "send_uncertain")
      template.lifecycle_handlers.doConfigure(pairing_driver, interrupted_device)
      assert(#interrupted_device.sent == 3)
      assert(interrupted_device.sent[1] == pairing_messages.contact.configure)
      assert(interrupted_device.sent[2] == pairing_messages.action.bind)
      assert(interrupted_device.sent[3] == pairing_messages.action.configure)

      -- The SDK fallback publishes Diagnostics once for each previously
      -- unseen cluster/command pair, but does not emit sensor events or send.
      local fallback_publications = 0
      event_adapter.publish_diagnostics = function(device, state)
        fallback_publications = fallback_publications + 1
        assert(diagnostics.summary(state).last_unhandled_message ~= nil)
      end
      template.zigbee_handlers.fallback(pairing_driver, pairing_device,
        make_rx(0x000A, 0x00, {}, 0x00))
      template.zigbee_handlers.fallback(pairing_driver, pairing_device,
        make_rx(0x000A, 0x00, {}, 0x01))
      template.zigbee_handlers.fallback(pairing_driver, pairing_device,
        make_rx(0x0019, 0x01, {}, 0x01))
      template.zigbee_handlers.fallback(pairing_driver, pairing_device,
        make_rx(0xFCC0, 0x44, {}, 0x01))
      local pairing_diagnostics = diagnostics.summary(pairing_runtime.diagnostics)
      assert(pairing_diagnostics.unhandled_message_count == 4)
      assert(pairing_diagnostics.unhandled_cluster_command_counts["000A/00"] == 2)
      assert(pairing_diagnostics.unhandled_cluster_command_counts["0019/01"] == 1)
      assert(pairing_diagnostics.unhandled_cluster_command_counts["FCC0/44"] == 1)
      assert(fallback_publications == 3)
      assert(#pairing_device.sent == 4)
      assert(pairing_runtime.engine.config.wake == nil)
    end)
    lifecycle.do_configure = original_do_configure
    zigbee.build_reporting_experiment = original_pairing_builder
    zigbee.build_identity_read = original_identity_builder
    event_adapter.publish_diagnostics = original_publish_diagnostics
    event_adapter.publish_configuration = original_publish_configuration
    if not pairing_ok then error(pairing_error, 0) end

    -- Exercise the real framework dispatch path with a capability-bearing
    -- profile retained from a prior driver. This must use our override, not
    -- ZigbeeDriver's capability-matching default.
    p100_device:expect_metadata_update({
      profile = "aqara-p100-comprehensive",
      provisioning_state = "PROVISIONED"
    })
    test.socket.device_lifecycle:__queue_receive({ p100_device.id, "driverSwitched" })
    test.wait_for_events()
    assert(p100_device:get_field(constants.FIELD.PERSISTED) ~= nil)
    assert(p100_device:get_field(constants.PROFILE_UPDATE_FIELD) == true)
    assert(p100_device:get_field(constants.PROFILE_UPDATE_ATTEMPTS_FIELD) == 1)
    assert(p100_device.profile.components.main.capabilities[capabilities.switch.ID] ~= nil)

    local contact_report = {
      { 0x0000, data_types.Boolean.ID, false }
    }
    test.socket.zigbee:__queue_receive({
      p100_device.id,
      incoming_report(p100_device, 0x0006, contact_report)
    })
    test.wait_for_events()
    local saved = p100_device:get_field(constants.FIELD.PERSISTED)
    local summary = diagnostics.summary(saved.diagnostics)
    assert(summary.last_message.cluster == 0x0006)
    assert(summary.last_record.attribute == 0x0000)
    assert(summary.last_message.direction == "server_to_client")
    assert(summary.last_message.manufacturer_flag_known == true)
    assert(summary.last_message.manufacturer_flag == false)
    assert(summary.last_record.classification == "contact",
      string.format("classification=%s reason=%s dtype=%s value=%s",
        tostring(summary.last_record.classification),
        tostring(summary.last_record.reason),
        tostring(summary.last_record.data_type),
        tostring(summary.last_record.value)))
    assert(saved.engine.mode.mode == 3)
    assert(summary.last_application_event.kind == "contact")
    assert(summary.last_application_event.value == "closed")

    local telemetry_payload = "\x17\x21\x06\x0B\x18\x20\x64"
    local telemetry_report = {
      { 0x00F7, data_types.OctetString.ID, telemetry_payload },
      { 0x010C, data_types.Uint8.ID, 5 },
      { 0x01ED, data_types.Boolean.ID, false }
    }
    test.socket.zigbee:__queue_receive({
      p100_device.id,
      incoming_report(p100_device, 0xFCC0,
        telemetry_report, constants.MANUFACTURER_CODE)
    })
    test.wait_for_events()
    saved = p100_device:get_field(constants.FIELD.PERSISTED)
    summary = diagnostics.summary(saved.diagnostics)
    assert(summary.last_message.manufacturer_code == constants.MANUFACTURER_CODE)
    assert(summary.last_telemetry.status == "complete")
    assert(summary.last_telemetry.percent == 100)
    assert(summary.last_telemetry.millivolts == 2822)
    assert(saved.engine.config.entries.sensitivity.observed_value == 5)
    assert(saved.engine.config.entries.movementDetection.observed_value == false)

    local prevent_leave = {
      { 0x00FC, data_types.Boolean.ID, false }
    }
    test.socket.zigbee:__queue_receive({
      p100_device.id,
      incoming_report(p100_device, 0xFCC0,
        prevent_leave, constants.MANUFACTURER_CODE)
    })
    test.wait_for_events()
    saved = p100_device:get_field(constants.FIELD.PERSISTED)
    assert(saved.diagnostics.record_counts["FCC0/00FC"] == 1)

    local action_report = {
      { 0x0055, data_types.Uint16.ID, 2 }
    }
    test.socket.zigbee:__queue_receive({
      p100_device.id,
      incoming_report(p100_device, 0x0101, action_report)
    })
    test.wait_for_events()
    saved = p100_device:get_field(constants.FIELD.PERSISTED)
    assert(saved.diagnostics.last_record.cluster == 0x0101)
    assert(saved.diagnostics.last_record.classification == "action")
    local action_summary = diagnostics.summary(saved.diagnostics)
    assert(action_summary.last_application_event.kind == "action")
    assert(action_summary.last_application_event.value == "vibration")

    local analog_report = incoming_report(p100_device, 0x000C,
      { { 0x0055, data_types.Uint16.ID, 123 } }, nil, 2)
    test.socket.zigbee:__queue_receive({ p100_device.id, analog_report })
    test.wait_for_events()
    saved = p100_device:get_field(constants.FIELD.PERSISTED)
    assert(saved.diagnostics.last_record.endpoint == 2)
    assert(saved.diagnostics.last_record.cluster == 0x000C)
    assert(saved.diagnostics.last_record.classification == "ignored")

    local reset_report = {
      { 0xFFF0, data_types.OctetString.ID,
        "\xAA\x10\x05\x41\x87\x01\x01\x10\x00" }
    }
    test.socket.zigbee:__queue_receive({
      p100_device.id,
      incoming_report(p100_device, 0x0000, reset_report)
    })
    test.wait_for_events()
    saved = p100_device:get_field(constants.FIELD.PERSISTED)
    assert(saved.diagnostics.reset_request_count == 1)

    local firmware_report = {
      { 0x0001, data_types.Uint8.ID, 21 },
      { 0x0002, data_types.Uint8.ID, 3 },
      { 0x0003, data_types.Uint8.ID, 1 },
      { 0x0004, data_types.CharString.ID, "Aqara" },
      { 0x0005, data_types.CharString.ID, constants.MODEL },
      { 0x0006, data_types.CharString.ID, "20260206" },
      { 0x4000, data_types.CharString.ID, "0.0.0_0024" }
    }
    test.socket.zigbee:__queue_receive({
      p100_device.id,
      incoming_report(p100_device, 0x0000, firmware_report)
    })
    test.wait_for_events()
    saved = p100_device:get_field(constants.FIELD.PERSISTED)
    local firmware = diagnostics.summary(saved.diagnostics).firmware
    assert(firmware.application_version == 21)
    assert(firmware.stack_version == 3)
    assert(firmware.hardware_version == 1)
    assert(firmware.manufacturer_name == "Aqara")
    assert(firmware.model_identifier == constants.MODEL)
    assert(firmware.date_code == "20260206")
    assert(firmware.software_build_id == "0.0.0_0024")

    local template = require "driver_template"
    local read = read_attr_response.ReadAttributeResponse.deserialize(
      buf.Reader("\x16\x01\x00\x20\x05"))
    local read_rx = make_rx(0xFCC0, 0x01, read, 0x08)
    template.zigbee_handlers.global[0xFCC0][0x01](nil, p100_device, read_rx)
    test.wait_for_events()
    saved = p100_device:get_field(constants.FIELD.PERSISTED)
    assert(saved.diagnostics.last_record.attribute == 0x0116)
    assert(saved.diagnostics.last_record.classification == "setting")
    assert(saved.engine.config.entries.deviceMode.observed_value == 5)

    -- A malformed SDK record without an explicit ZCL status must not be
    -- normalized as a successful read or overwrite the observed setting.
    local missing_status_rx = make_rx(0xFCC0, 0x01, {
      attr_records = {
        {
          attr_id = data_types.Uint16(0x0116),
          data_type = data_types.Uint8.ID,
          data = data_types.Uint8(3)
        }
      }
    }, 0x08)
    template.zigbee_handlers.global[0xFCC0][0x01](nil, p100_device, missing_status_rx)
    test.wait_for_events()
    saved = p100_device:get_field(constants.FIELD.PERSISTED)
    assert(saved.diagnostics.last_record.status == nil)
    assert(saved.diagnostics.last_record.classification == "ignored")
    assert(saved.diagnostics.last_record.reason == "read not successful")
    assert(saved.engine.config.entries.deviceMode.observed_value == 5)

    local read_error = read_attr_response.ReadAttributeResponse.deserialize(
      buf.Reader("\x16\x01\x86"))
    local read_error_rx = make_rx(0xFCC0, 0x01, read_error, 0x08)
    template.zigbee_handlers.global[0xFCC0][0x01](nil, p100_device, read_error_rx)
    test.wait_for_events()
    saved = p100_device:get_field(constants.FIELD.PERSISTED)
    assert(saved.diagnostics.last_record.attribute == 0x0116)
    assert(saved.diagnostics.last_record.status == 0x86)
    assert(saved.diagnostics.last_record.data_type == nil)
    assert(saved.diagnostics.last_record.classification == "ignored")

    local write = write_attr_response.WriteAttributeResponse.deserialize(buf.Reader("\x00"))
    local write_rx = make_rx(0xFCC0, 0x04, write, 0x08)
    template.zigbee_handlers.global[0xFCC0][0x04](nil, p100_device, write_rx)
    test.wait_for_events()
    saved = p100_device:get_field(constants.FIELD.PERSISTED)
    assert(saved.diagnostics.last_response.command == 0x04)
    assert(saved.diagnostics.last_response.result == "unmatched")
    assert(saved.diagnostics.last_response.manufacturer_unflagged == true)
    assert(saved.diagnostics.last_response.response_sequence == 0x55)
    assert(saved.diagnostics.last_response.request_sequence_hint == nil)

    local default = default_response.DefaultResponse.deserialize(buf.Reader("\x02\x00"))
    local default_rx = make_rx(0xFCC0, 0x0B, default, 0x08)
    template.zigbee_handlers.global[0xFCC0][0x0B](nil, p100_device, default_rx)
    test.wait_for_events()
    saved = p100_device:get_field(constants.FIELD.PERSISTED)
    assert(saved.diagnostics.last_response.command == 0x0B)
    assert(saved.diagnostics.last_response.result == "unmatched")

    check_sdk_parsers_and_handler_registration()

    local item = assert(settings.encode("deviceMode", 5))
    local forged = {
      name = "deviceMode", value = 5, endpoint = 1, cluster = 0xFCC0,
      manufacturer = 0x115F, attr = 0x9999, dtype = 0x20
    }
    assert(zigbee.build_write(p100_device, forged) == nil)

    local message = assert(zigbee.build_write(p100_device, item))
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
    assert(type(zigbee.sequence(message)) == "number")
    assert(message:get_length() > 0)
    assert(#message:get_fields() > 0)
    assert(type(message:pretty_print()) == "string")
    test.socket.zigbee:__expect_send({ p100_device.id, message })
    p100_device:send(message)
    test.wait_for_events()

    local read_message = assert(zigbee.build_read(
      p100_device, 0xFCC0, 0x0116, constants.MANUFACTURER_CODE, 1))
    local read_header = read_message.body.zcl_header
    local read_body = read_message.body.zcl_body or read_message.body
    assert(read_message.address_header.cluster.value == 0xFCC0)
    assert(read_message.address_header.dest_endpoint.value == 1)
    assert(read_header.frame_ctrl:is_mfg_specific_set())
    assert(read_header.frame_ctrl.value == 0x04)
    assert(read_header.mfg_code.value == 0x115F)
    assert(read_header.cmd.value == 0x00)
    assert(read_body.attr_ids[1].value == 0x0116)
    test.socket.zigbee:__expect_send({ p100_device.id, read_message })
    p100_device:send(read_message)
    test.wait_for_events()

    local bool_item = assert(settings.encode("movementDetection", false))
    local bool_message = assert(zigbee.build_write(p100_device, bool_item))
    local bool_body = bool_message.body.zcl_body or bool_message.body
    assert(bool_body.attr_records[1].data_type.value == 0x10)
    assert(bool_body.attr_records[1].data.value == false)
    test.socket.zigbee:__expect_send({ p100_device.id, bool_message })
    p100_device:send(bool_message)
    test.wait_for_events()

    local interval_item = assert(settings.encode("reportInterval", 300))
    local interval_message = assert(zigbee.build_write(p100_device, interval_item))
    local interval_body = interval_message.body.zcl_body or interval_message.body
    assert(interval_body.attr_records[1].data_type.value == 0x23)
    assert(interval_body.attr_records[1].data.value == 300)
    test.socket.zigbee:__expect_send({ p100_device.id, interval_message })
    p100_device:send(interval_message)
    test.wait_for_events()

    -- A rejected profile migration gets one persisted retry, never an
    -- unbounded infoChanged loop. init on the old profile makes no request.
    local probe = { profile = profile, fields = {}, metadata_updates = {} }
    function probe:get_field(key) return self.fields[key] end
    function probe:set_field(key, value, options) self.fields[key] = value end
    function probe:supports_capability_by_id() return false end
    function probe:try_update_metadata(metadata)
      self.metadata_updates[#self.metadata_updates + 1] = metadata
    end
    lifecycle.init(nil, probe)
    assert(#probe.metadata_updates == 0)
    lifecycle.driver_switched(nil, probe)
    assert(#probe.metadata_updates == 1)
    assert(probe.metadata_updates[1].profile == constants.PROFILE_NAME)
    assert(probe.metadata_updates[1].provisioning_state == "PROVISIONED")
    lifecycle.do_configure(nil, probe)
    assert(#probe.metadata_updates == 1)
    lifecycle.info_changed(nil, probe)
    assert(#probe.metadata_updates == 2)
    assert(probe.metadata_updates[2].profile == constants.PROFILE_NAME)
    assert(probe.metadata_updates[2].provisioning_state == nil)
    lifecycle.info_changed(nil, probe)
    assert(#probe.metadata_updates == 2)
    assert(probe:get_field(constants.PROFILE_UPDATE_ATTEMPTS_FIELD) == 2)

    -- H34 eligibility is independent for contact and action.
    local h34_runtime = lifecycle.get_state(p100_device)
    h34_runtime.engine = engine.new()
    h34_runtime.diagnostics = diagnostics.new()
    h34_runtime.reporting_experiment = reporting_experiment.new()
    h34_runtime.diagnostics.last_application_event = {
      at = 1, kind = "action", value = "vibration"
    }
    lifecycle.persist(p100_device, h34_runtime)
    local fake_driver = {
      environment_info = { hub_zigbee_eui = zigbee_test_utils.mock_hub_eui }
    }
    local config_handlers =
      template.capability_handlers[constants.CAPABILITY.CONFIGURATION]
    -- Native reports on either target do not prohibit an explicit recovery.
    diagnostics.observe_observation(h34_runtime.diagnostics,{kind="contact",value="closed",report=true},2)
    lifecycle.persist(p100_device,h34_runtime)
    -- The explicit H34 command sends both real SDK frames immediately.
    local h34_messages = assert(zigbee.build_reporting_experiment(
      p100_device, zigbee_test_utils.mock_hub_eui, "contact"))
    local h34_timer_callbacks = {}
    local h34_thread = p100_device.thread or {}
    h34_thread.call_with_delay = function(_, delay, callback)
      h34_timer_callbacks[#h34_timer_callbacks + 1] = {
        delay = delay, callback = callback
      }
      return #h34_timer_callbacks
    end
    p100_device.thread = h34_thread
    local original_h34_builder = zigbee.build_reporting_experiment
    zigbee.build_reporting_experiment = function()
      return h34_messages
    end
    test.socket.zigbee:__expect_send({ p100_device.id, h34_messages.bind })
    test.socket.zigbee:__expect_send({ p100_device.id, h34_messages.configure })
    config_handlers.startContactReportingExperiment(fake_driver, p100_device, {})
    test.wait_for_events()
    zigbee.build_reporting_experiment = original_h34_builder
    local h34_saved = p100_device:get_field(constants.FIELD.PERSISTED)
    assert(h34_saved.reporting_experiment.status == "awaiting_response")

    local h34_response = configure_reporting_response.ConfigureReportingResponse.deserialize(
      buf.Reader("\x00"))
    local h34_response_rx = make_rx(0x0006, 0x07, h34_response, 0x08)
    template.zigbee_handlers.global[0x0006][0x07](
      fake_driver, p100_device, h34_response_rx)
    test.wait_for_events()
    h34_saved = p100_device:get_field(constants.FIELD.PERSISTED)
    assert(h34_saved.reporting_experiment.status == "acknowledged")
    assert(h34_saved.reporting_experiment.response_status == 0)
    assert(h34_saved.diagnostics.last_reporting_response.matched == true)

    -- An acknowledged target can be explicitly repeated, but not inside the
    -- 130-second late-response guard.
    config_handlers.startContactReportingExperiment(fake_driver, p100_device, {})
    h34_saved = p100_device:get_field(constants.FIELD.PERSISTED)
    assert(h34_saved.reporting_experiment.target == "contact")
    assert(h34_saved.reporting_experiment.status == "acknowledged")

    -- Once the guard has elapsed, the independent action target is eligible.
    h34_runtime.reporting_experiment.guard_started_at = 0
    h34_runtime.reporting_experiment.guard_until = 0
    h34_runtime.diagnostics = diagnostics.new()
    lifecycle.persist(p100_device, h34_runtime)
    local action_h34_messages = assert(zigbee.build_reporting_experiment(
      p100_device, zigbee_test_utils.mock_hub_eui, "action"))
    zigbee.build_reporting_experiment = function()
      return action_h34_messages
    end
    test.socket.zigbee:__expect_send({ p100_device.id, action_h34_messages.bind })
    test.socket.zigbee:__expect_send({ p100_device.id, action_h34_messages.configure })
    config_handlers.startActionReportingExperiment(fake_driver, p100_device, {})
    test.wait_for_events()
    zigbee.build_reporting_experiment = original_h34_builder
    h34_saved = p100_device:get_field(constants.FIELD.PERSISTED)
    assert(h34_saved.reporting_experiment.target == "action")
    assert(h34_saved.reporting_experiment.status == "awaiting_response")
    assert(h34_saved.reporting_experiment.results.contact.status == "acknowledged")
    template.zigbee_handlers.global[0x0101][0x07](fake_driver,p100_device,
      make_rx(0x0101,0x07,h34_response,0x0C,0x115F))
    test.wait_for_events()
    assert(h34_runtime.reporting_experiment.status=="acknowledged")

    -- The diagnostic mode read is also an explicit send-now command, not a
    -- request queued for the next unsolicited report.
    h34_runtime.engine = engine.new()
    assert(engine.declare(h34_runtime.engine, 3))
    h34_runtime.reporting_experiment = reporting_experiment.new()
    h34_runtime.diagnostics = diagnostics.new()
    lifecycle.persist(p100_device, h34_runtime)
    local expected_read = assert(zigbee.build_read(p100_device, 0xFCC0, 0x0116, 0x115F, 1))
    local real_read_builder = zigbee.build_read
    zigbee.build_read = function(device, cluster, attr, manufacturer, ep)
      assert(cluster == 0xFCC0 and attr == 0x0116 and manufacturer == 0x115F and ep == 1)
      return expected_read
    end
    test.socket.zigbee:__expect_send({p100_device.id, expected_read})
    config_handlers.requestModeRead(fake_driver, p100_device, {})
    test.wait_for_events()
    zigbee.build_read = real_read_builder
    assert(h34_runtime.diagnostics.mode_read.status == "awaiting_response")
    local mode_read_response = read_attr_response.ReadAttributeResponse.deserialize(
      buf.Reader("\x16\x01\x00\x20\x05"))
    template.zigbee_handlers.global[0xFCC0][0x01](fake_driver, p100_device,
      make_rx(0xFCC0, 0x01, mode_read_response, 0x0C, 0x115F))
    test.wait_for_events()
    assert(h34_runtime.diagnostics.mode_read.status == "observed")
    assert(h34_runtime.diagnostics.mode_read.observed == 5)
    assert(h34_runtime.engine.mode.observed == 5)
    assert(h34_runtime.engine.mode.mode == nil)
    assert(h34_runtime.engine.mode.conflict == true)
    assert(h34_runtime.diagnostics.mode_read.conflicted_mode == 3)
    assert(h34_runtime.diagnostics.mode_read.conflicted_source == "user-declared")
    local saved_conflict = p100_device:get_field(constants.FIELD.PERSISTED)
    assert(saved_conflict.engine.mode.conflict == true)
    assert(saved_conflict.diagnostics.mode_read.conflicted_mode == 3)
    assert(engine.request(h34_runtime.engine, "doorWindowType", 1))
    local pending, why = engine.status(h34_runtime.engine, "doorWindowType")
    assert(pending == "pending" and why:find("waiting for mode", 1, true))
    assert(engine.declare(h34_runtime.engine, 5))
    assert(not h34_runtime.engine.mode.conflict)
  end
)

test.register_coroutine_test(
  "Aqara P100 Step D1 SDK profile events, custom schemas and mode command dispatch",
  function()
    local QUIET = { visibility = { displayed = false } }
    local function expect_message(event)
      test.socket.capability:__expect_send(
        schema_device:generate_test_message("main", event))
    end
    local function expect_custom(capability_id, attribute, value, options)
      local capability = assert(capabilities[capability_id], capability_id)
      expect_message(capability[attribute](value, options))
    end
    local function utc(value)
      return os.date("!%Y-%m-%dT%H:%M:%SZ", math.floor(value))
    end
    local function expect_mode_events(mode, observed, evidence, conflict)
      expect_custom(constants.CAPABILITY.CONFIGURATION, "operatingMode", mode)
      expect_custom(constants.CAPABILITY.CONFIGURATION, "observedMode", observed, QUIET)
      expect_custom(constants.CAPABILITY.CONFIGURATION, "modeEvidence", evidence, QUIET)
      expect_custom(constants.CAPABILITY.CONFIGURATION, "modeConflict", conflict, QUIET)
    end
    local function tile_time(value)
      local iso=utc(value)
      return iso:sub(12,19).."Z "..iso:sub(1,10)
    end
    local function expect_diagnostics(d)
      expect_custom(constants.CAPABILITY.DIAGNOSTICS, "lastReport",
        "0101/0A | EP1 S>C M-- #1 A0055 T21 action | "..utc(d.last_record.at), QUIET)
      expect_custom(constants.CAPABILITY.DIAGNOSTICS, "lastReportAt",
        tile_time(d.last_record.at), QUIET)
      expect_custom(constants.CAPABILITY.DIAGNOSTICS, "lastApplicationReportAt",
        tile_time(d.last_application_report_at), QUIET)
      expect_custom(constants.CAPABILITY.DIAGNOSTICS, "lastSensorEvent",
        "vibration | action classified; prior emission unknown @"..utc(d.last_application_event.at), QUIET)
      expect_custom(constants.CAPABILITY.DIAGNOSTICS, "lastSensorEventAt",
        tile_time(d.last_application_event.at), QUIET)
      expect_custom(constants.CAPABILITY.DIAGNOSTICS, "telemetryStatus",
        "complete", QUIET)
      expect_custom(constants.CAPABILITY.DIAGNOSTICS, "lastTelemetryReportAt",
        tile_time(d.last_telemetry_report_at), QUIET)
      expect_custom(constants.CAPABILITY.DIAGNOSTICS, "applicationVersion",
        d.firmware.application_version, QUIET)
      expect_custom(constants.CAPABILITY.DIAGNOSTICS, "stackVersion",
        d.firmware.stack_version, QUIET)
      expect_custom(constants.CAPABILITY.DIAGNOSTICS, "hardwareVersion",
        d.firmware.hardware_version, QUIET)
      expect_custom(constants.CAPABILITY.DIAGNOSTICS, "manufacturerName",
        d.firmware.manufacturer_name, QUIET)
      expect_custom(constants.CAPABILITY.DIAGNOSTICS, "modelIdentifier",
        d.firmware.model_identifier, QUIET)
      expect_custom(constants.CAPABILITY.DIAGNOSTICS, "dateCode",
        d.firmware.date_code, QUIET)
      expect_custom(constants.CAPABILITY.DIAGNOSTICS, "softwareBuildId",
        d.firmware.software_build_id, QUIET)
      expect_message(capabilities.firmwareUpdate.currentVersion(d.firmware.software_build_id))
    end

    -- init-time expectations are registered in test_init (before dispatch).
    test.wait_for_events()

    -- Seed a bounded, already-decoded diagnostic snapshot as if reports had
    -- arrived before the profile refresh. infoChanged must republish it.
    local now = os.time()
    local runtime = lifecycle.get_state(schema_device)
    local meta = {
      endpoint = 1, cluster = 0x0101, command = 0x0A,
      direction = "server_to_client", manufacturer = false, sequence = 0x55
    }
    diagnostics.observe_message(runtime.diagnostics, meta, now, 1)
    diagnostics.observe_record(runtime.diagnostics, meta, 0x0055, 0x21, 0,
      { kind = "action" })
    diagnostics.observe_valid_application(runtime.diagnostics, now)
    diagnostics.observe_observation(runtime.diagnostics,
      { kind = "action", value = "vibration", report = true }, now)
    diagnostics.observe_telemetry(runtime.diagnostics,
      { status = "complete", percent = 0, millivolts = 2822, issues = {} }, now, true)
    diagnostics.observe_firmware(runtime.diagnostics, 0x0001, 0x20, 21, 0)
    diagnostics.observe_firmware(runtime.diagnostics, 0x0002, 0x20, 2, 0)
    diagnostics.observe_firmware(runtime.diagnostics, 0x0003, 0x20, 1, 0)
    diagnostics.observe_firmware(runtime.diagnostics, 0x0004, 0x42, "Aqara", 0)
    diagnostics.observe_firmware(runtime.diagnostics, 0x0005, 0x42, constants.MODEL, 0)
    diagnostics.observe_firmware(runtime.diagnostics, 0x0006, 0x42, "2024-01-01", 0)
    diagnostics.observe_firmware(runtime.diagnostics, 0x4000, 0x42, "1.0", 0)
    lifecycle.persist(schema_device, runtime)
    event_adapter.reset_published_state(schema_device)

    test.socket.capability:__expect_send(
      schema_device:generate_test_message("main",
        capabilities.button.supportedButtonValues({ "pushed" }, QUIET)))
    test.socket.capability:__expect_send(
      schema_device:generate_test_message("main",
        capabilities.button.numberOfButtons(1, QUIET)))
    expect_custom(constants.CAPABILITY.CONFIGURATION, "calibrationGuidance",
      "Physical button only: keep the sensor still at the intended reference posture (door/window fully closed in door/window mode, or a stable vertical/horizontal reference in object mode). Press the top button three times. Check the LED and actual sensor reports. Remote calibration is unavailable.", QUIET)
    expect_mode_events("unknown", "unknown", "unknown", false)
    expect_custom(constants.CAPABILITY.CONFIGURATION, "configurationStatus",
      "No settings requested", QUIET)
    expect_diagnostics(diagnostics.summary(runtime.diagnostics))
    test.socket.device_lifecycle:__queue_receive(schema_device:generate_info_changed({}))
    test.wait_for_events()

    -- Validate every D1 event through the pinned SDK's real capability
    -- definitions and mock capability channel, not only callable stubs.
    for _, capability_id in ipairs(constants.REQUIRED_PROFILE_CAPABILITIES) do
      assert(event_adapter.supports(schema_device, capability_id),
        "SDK profile does not support " .. capability_id)
    end
    local orientation_capability = capabilities[constants.CAPABILITY.ORIENTATION]
    local posture_capability = capabilities[constants.CAPABILITY.POSTURE]
    local advanced_capability = capabilities[constants.CAPABILITY.ADVANCED]
    local observations = {
      { kind = "battery", value = 0 },
      { kind = "batteryVoltage", value = 2822 },
      { kind = "contact", value = "closed" },
      { kind = "action", value = "tripleTap", state_change = true },
      { kind = "button", value = "pushed", state_change = true },
      { kind = "orientation", value = "faceUp" },
      { kind = "posture", value = "normal" },
      { kind = "initialTiltAngle", value = 12.5, provisional = true },
      { kind = "stationaryTiltAngle", value = 1.5, provisional = true },
      { kind = "tiltAngleDeviation", value = 2.5, provisional = true },
      { kind = "peakTiltAngle", value = 3.5, provisional = true },
      { kind = "vibrationDuration", value = 2, provisional = true },
      { kind = "movementDuration", value = 3, provisional = true }
    }
    expect_message(capabilities.battery.battery(0))
    expect_message(capabilities.voltageMeasurement.voltage({ value = 2.822, unit = "V" }))
    expect_message(capabilities.contactSensor.contact.closed())
    expect_custom(constants.CAPABILITY.ACTION, "lastAction", "tripleTap",
      { state_change = true })
    expect_message(capabilities.button.button.pushed({ state_change = true }))
    expect_message(orientation_capability.orientation("faceUp"))
    expect_message(posture_capability.posture("normal"))
    expect_message(advanced_capability.initialTiltAngle(12.5))
    expect_message(advanced_capability.stationaryTiltAngle(1.5))
    expect_message(advanced_capability.tiltAngleDeviation(2.5))
    expect_message(advanced_capability.peakTiltAngle(3.5))
    expect_message(advanced_capability.vibrationDuration(2))
    expect_message(advanced_capability.movementDuration(3))
    for _, observation in ipairs(observations) do
      local emitted = event_adapter.emit_observations(schema_device, { observation })
      assert(emitted == 1, "SDK capability event failed for " .. observation.kind)
    end
    test.wait_for_events()

    -- Real SDK capability dispatch: same-value confirmation remains an
    -- explicit state change, while a rejected change republishes current mode.
    expect_custom(constants.CAPABILITY.CONFIGURATION, "operatingMode", "object",
      { state_change = true })
    expect_custom(constants.CAPABILITY.CONFIGURATION, "modeEvidence", "userDeclared", QUIET)
    test.socket.capability:__queue_receive({
      schema_device.id,
      { capability = constants.CAPABILITY.CONFIGURATION, component = "main",
        command = "confirmOperatingMode", args = { "object" } }
    })
    test.wait_for_events()
    local saved = schema_device:get_field(constants.FIELD.PERSISTED)
    assert(saved.engine.mode.mode == 5)
    assert(saved.engine.mode.source == "user-declared")
    assert((saved.engine.config.entries.deviceMode or {}).desired == nil)

    expect_custom(constants.CAPABILITY.CONFIGURATION, "operatingMode", "object",
      { state_change = true })
    test.socket.capability:__queue_receive({
      schema_device.id,
      { capability = constants.CAPABILITY.CONFIGURATION, component = "main",
        command = "confirmOperatingMode", args = { "object" } }
    })
    test.wait_for_events()

    runtime = lifecycle.get_state(schema_device)
    local revision = assert(engine.request(runtime.engine, "deviceMode", 3))
    assert(revision ~= nil)
    lifecycle.persist(schema_device, runtime)
    expect_custom(constants.CAPABILITY.CONFIGURATION, "operatingMode", "object")
    test.socket.capability:__queue_receive({
      schema_device.id,
      { capability = constants.CAPABILITY.CONFIGURATION, component = "main",
        command = "confirmOperatingMode", args = { "doorWindow" } }
    })
    test.wait_for_events()
    saved = schema_device:get_field(constants.FIELD.PERSISTED)
    assert(saved.engine.mode.mode == 5)
    assert(saved.engine.config.entries.deviceMode.desired == 3)

    -- Exercise the real SDK dispatcher for retryPending. Only a failed,
    -- explicitly managed setting is reset; no Zigbee write is sent.
    runtime = lifecycle.get_state(schema_device)
    -- Isolate this command-dispatch scenario from the earlier pending mode
    -- preference exercised by the profile-migration test above.
    runtime.engine = engine.new()
    assert(engine.request(runtime.engine, "sensitivity", 5))
    local retry_now = os.time()
    assert(engine.wake(runtime.engine, retry_now))
    local candidate = assert(engine.next(runtime.engine, retry_now))
    local failed_tx = assert(engine.reserve(runtime.engine, candidate, 0, retry_now))
    local _, failed_status = engine.response(runtime.engine, {
      endpoint = failed_tx.endpoint,
      cluster = failed_tx.cluster,
      manufacturer = failed_tx.manufacturer,
      direction = "server_to_client",
      command = 0x04,
      records = { { status = 0x86, attribute = failed_tx.attr } }
    }, retry_now)
    assert(failed_status == "error")
    lifecycle.persist(schema_device, runtime)
    event_adapter.reset_published_state(schema_device)
    expect_custom(constants.CAPABILITY.CONFIGURATION, "configurationStatus",
      "sensitivity: failed (ZCL error 0x86)", QUIET)
    event_adapter.publish_configuration(schema_device, runtime.engine)
    test.wait_for_events()

    event_adapter.reset_published_state(schema_device)
    expect_custom(constants.CAPABILITY.CONFIGURATION, "configurationStatus",
      "sensitivity: pending (waiting for wake opportunity)", QUIET)
    test.socket.capability:__queue_receive({
      schema_device.id,
      { capability = constants.CAPABILITY.CONFIGURATION, component = "main",
        command = "retryPending", args = {} }
    })
    test.wait_for_events()
    saved = schema_device:get_field(constants.FIELD.PERSISTED)
    assert(saved.engine.config.entries.sensitivity.failed == nil)
    assert(saved.engine.config.entries.sensitivity.attempts == 0)
    assert(engine.status(lifecycle.get_state(schema_device).engine, "sensitivity") == "pending")

  end,
  { test_init = function()
      package.loaded["driver_template"] = nil
      schema_device = make_device(comprehensive_profile)
      test.mock_device.add_test_device(schema_device)
      local Q = { visibility = { displayed = false } }
      local CONF = capabilities[constants.CAPABILITY.CONFIGURATION]
      local function exp(ev)
        test.socket.capability:__expect_send(
          schema_device:generate_test_message("main", ev))
      end
      exp(capabilities.button.supportedButtonValues({ "pushed" }, Q))
      exp(capabilities.button.numberOfButtons(1, Q))
      exp(CONF.calibrationGuidance("Physical button only: keep the sensor still at the intended reference posture (door/window fully closed in door/window mode, or a stable vertical/horizontal reference in object mode). Press the top button three times. Check the LED and actual sensor reports. Remote calibration is unavailable.", Q))
      exp(CONF.operatingMode("unknown"))
      exp(CONF.observedMode("unknown", Q))
      exp(CONF.modeEvidence("unknown", Q))
      exp(CONF.modeConflict(false, Q))
      exp(CONF.configurationStatus(
        "No settings requested", Q))
    end }
)

-- Use real SDK-decoded reports and native capability constructors, while
-- limiting the probe profile to the two event representations under test.
local acceleration_device
test.register_coroutine_test(
  "Aqara P100 experimental native acceleration report pairing",
  function()
    test.wait_for_events()
    local template = require "driver_template"
    local native = capabilities.accelerationSensor
    local action = capabilities[constants.CAPABILITY.ACTION]
    local function expect(event)
      test.socket.capability:__expect_send(
        acceleration_device:generate_test_message("main", event))
    end
    local function receive(cluster, attr, dtype, value, manufacturer)
      local message = incoming_report(acceleration_device, cluster,
        {{attr,dtype,value}}, manufacturer)
      template.zigbee_handlers.global[cluster][0x0A](nil, acceleration_device, message)
      test.wait_for_events()
    end
    local function movement(expected)
      expect(action.lastAction("movement", {state_change=true}))
      if expected then expect(native.acceleration[expected]()) end
      receive(0x0101,0x0055,data_types.Uint16.ID,1)
    end
    local function static(expected)
      expect(action.lastAction("static", {state_change=true}))
      if expected then expect(native.acceleration[expected]()) end
      receive(0xFCC0,0x01F3,data_types.Boolean.ID,true,0x115F)
    end
    movement() -- opt-in absent
    acceleration_device.preferences = {experimentalAcceleration=true}
    static() -- cannot clear an unpaired report
    movement("active")
    local initial = acceleration_device:get_field(constants.FIELD.PERSISTED)
    local since = initial.diagnostics.acceleration.active_since
    assert(type(since) == "string" and since:match("^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%dZ$"))
    movement() -- retain every exact action but don't repeat native state
    assert(acceleration_device:get_field(constants.FIELD.PERSISTED).diagnostics.acceleration.active_since == since)
    receive(0xFCC0,0x01F3,data_types.Boolean.ID,false,0x115F)
    assert(acceleration_device:get_field(constants.FIELD.PERSISTED).diagnostics.acceleration.active_since == since)
    static("inactive")
    assert(acceleration_device:get_field(constants.FIELD.PERSISTED).diagnostics.acceleration.active_since == nil)
    static()
    movement("active")
    local saved = acceleration_device:get_field(constants.FIELD.PERSISTED)
    assert(saved.diagnostics.acceleration.phase == "active")
    acceleration_device.preferences = {experimentalAcceleration=false}
    static()
    saved = acceleration_device:get_field(constants.FIELD.PERSISTED)
    assert(saved.diagnostics.acceleration.phase == nil)
    assert(saved.diagnostics.acceleration.active_since == nil)
    assert(saved.diagnostics.acceleration.last_value == "active")
    acceleration_device.preferences = {experimentalAcceleration=true}
    static()
    movement("active")
    -- Runtime reset discards the pairing and live-inferred mode without
    -- emitting any state. A fresh genuine movement can begin a new pair.
    lifecycle.init(nil,acceleration_device)
    test.wait_for_events()
    local runtime = lifecycle.get_state(acceleration_device)
    assert(runtime.diagnostics.acceleration.phase == nil)
    assert(runtime.diagnostics.acceleration.active_since == nil)
    assert(runtime.engine.mode.mode == nil)
    movement("active")
    static("inactive")
  end,
  { test_init = function()
      package.loaded["driver_template"] = nil
      local probe_profile = {
        id = "acceleration-probe-profile",
        name = "acceleration-probe-profile",
        components = {main = {id="main",categories={},capabilities={
          [capabilities.accelerationSensor.ID] = {id=capabilities.accelerationSensor.ID},
          [constants.CAPABILITY.ACTION] = {id=constants.CAPABILITY.ACTION}
        }}}
      }
      acceleration_device = make_device(probe_profile)
      test.mock_device.add_test_device(acceleration_device)
    end }
)

local reset_device
test.register_coroutine_test(
  "Aqara P100 supervised reset-prevention reply: real SDK report and write",
  function()
    test.wait_for_events()
    local template=require "driver_template"
    local handlers=template.capability_handlers[constants.CAPABILITY.CONFIGURATION]
    local request="\xAA\x10\x05\x41\x87\x01\x01\x10\x00"
    local reply="\xAA\x10\x05\x41\x47\x01\x01\x10\x01"
    local function receive(value,manufacturer,endpoint,dtype)
      local frame=incoming_report(reset_device,0x0000,
        {{0xFFF0,dtype or data_types.OctetString.ID,value}},manufacturer,endpoint)
      template.zigbee_handlers.global[0x0000][0x0A](nil,reset_device,frame)
      test.wait_for_events()
    end
    local function state()
      return reset_device:get_field(constants.FIELD.PERSISTED).diagnostics
    end
    handlers.armResetExperiment(nil,reset_device,{})
    assert(state().reset_experiment==nil)
    receive(request)
    assert(state().reset_request_count==1 and state().reset_experiment==nil)
    assert(state().previous_reset_request_at==nil)
    local first_at=state().last_reset_request_at
    handlers.armResetExperiment(nil,reset_device,{})
    assert(state().reset_experiment.status=="armed")
    receive(request:sub(1,4))
    receive(request,nil,2)
    receive(request,0x1234)
    receive(request,nil,1,data_types.CharString.ID)
    assert(state().reset_experiment.status=="armed")
    -- Reserve on a fresh wake; reset only the test's ephemeral wake state.
    local runtime=lifecycle.get_state(reset_device)
    runtime.engine=engine.new(engine.snapshot(runtime.engine))
    local expected=assert(zigbee.build_reset_reply(reset_device))
    local header=expected.body.zcl_header
    local body=expected.body.zcl_body or expected.body
    assert(expected.address_header.cluster.value==0)
    assert(expected.address_header.dest_endpoint.value==1)
    assert(header.frame_ctrl:is_mfg_specific_set() and header.mfg_code.value==0x115F)
    assert(header.cmd.value==0x02 and #body.attr_records==1)
    local rec=body.attr_records[1]
    assert(rec.attr_id.value==0xFFF0 and rec.data_type.value==0x41)
    assert(rec.data.value==reply and #rec.data.value==9)
    -- The pinned APIv22 object exposes typed fields and length, not a
    -- public serialize method. Verify the SDK octet-string length prefix
    -- through the type's length contract and exercise the real send path.
    assert(rec.data:get_length()==1+#reply)
    assert(expected:get_length()>0 and #expected:get_fields()>0)
    local original=zigbee.build_reset_reply
    zigbee.build_reset_reply=function() return expected end
    test.socket.zigbee:__expect_send({reset_device.id,expected})
    receive(request,0x115F)
    zigbee.build_reset_reply=original
    assert(state().reset_experiment.status=="awaiting_response")
    assert(state().reset_request_count==2)
    if state().last_reset_request_at>first_at then
      assert(state().previous_reset_request_at==first_at)
    end
    receive(request)
    handlers.cancelResetExperiment(nil,reset_device,{})
    assert(state().reset_experiment.status=="awaiting_response")
    local deadline=state().reset_experiment.deadline
    local default_ok=default_response.DefaultResponse.deserialize(buf.Reader("\x02\x00"))
    template.zigbee_handlers.global[0][0x0B](nil,reset_device,
      make_rx(0,0x0B,default_ok,0x08))
    test.wait_for_events()
    assert(state().reset_experiment.status=="awaiting_response")
    assert(state().reset_experiment.default_success_count==1)
    assert(state().reset_experiment.deadline==deadline)
    assert(state().reset_experiment.response_status==nil)
    local success=write_attr_response.WriteAttributeResponse.deserialize(buf.Reader("\x00"))
    template.zigbee_handlers.global[0][0x04](nil,reset_device,
      make_rx(0,0x04,success,0x08))
    test.wait_for_events()
    assert(state().reset_experiment.status=="acknowledged")
    assert(state().reset_experiment.response_status==0)
    assert(state().reset_experiment.default_success_count==1)
    receive(request)
    handlers.armResetExperiment(nil,reset_device,{})
    assert(state().reset_experiment.status=="acknowledged")
    lifecycle.init(nil,reset_device)
    test.wait_for_events()
    assert(state().reset_experiment.status=="acknowledged")
    assert(state().reset_experiment.guard_until~=nil)
  end,
  {test_init=function()
    package.loaded["driver_template"]=nil
    reset_device=make_device(profile)
    test.mock_device.add_test_device(reset_device)
  end}
)

-- H23 feasibility only. Construct the S4 candidate using the pinned SDK
-- and inspect the transport boundary; never call device:send on it.
local calibration_probe
test.register_coroutine_test(
  "Aqara P100 calibration feasibility: candidate frame only, no live command",
  function()
    test.wait_for_events()
    local candidate=cluster_base.write_manufacturer_specific_attribute(
      calibration_probe,0xFCC0,0x0270,0x115F,data_types.Uint8,1)
    candidate:to_endpoint(1)
    local header=candidate.body.zcl_header
    local body=candidate.body.zcl_body or candidate.body
    assert(candidate.address_header.cluster.value==0xFCC0)
    assert(candidate.address_header.dest_endpoint.value==1)
    assert(header.frame_ctrl:is_mfg_specific_set() and header.mfg_code.value==0x115F)
    assert(header.cmd.value==0x02 and #body.attr_records==1)
    assert(body.attr_records[1].attr_id.value==0x0270)
    assert(body.attr_records[1].data_type.value==0x20)
    assert(body.attr_records[1].data.value==1)
    assert(candidate:get_length()>0 and #candidate:get_fields()>0)

    -- Audit the actual SDK module source in the hash-pinned test artifact.
    -- Pin the inspected send interface as a review gate, not a proof of
    -- radio delivery or queue lifetime. Any signature/forwarding change
    -- requires a fresh H23 assessment, never automatic enablement.
    local device_path=assert(package.searchpath("st.zigbee.device",package.path),
      "H23: SDK device source missing; reassess delivery contract")
    local device_source_file=assert(io.open(device_path,"r"))
    local device_source=device_source_file:read("*a")
    device_source_file:close()
    local signature=device_source:match("function%s+ZigbeeDevice:send%s*%(([^)]*)%)")
    assert(signature and signature:match("^%s*zb_tx%s*$"),
      "H23: ZigbeeDevice:send signature changed; reassess delivery contract")
    local send_body=device_source:match("function%s+ZigbeeDevice:send%s*%([^)]*%)(.-)\nend")
    assert(send_body and send_body:find("self.zigbee_channel:send(self.id, zb_tx)",1,true)
      and not send_body:match("%f[%w_]return%f[^%w_]"),
      "H23: ZigbeeDevice:send forwarding/return contract changed; reassess")
    print("H23 SDK send signature/forwarding review gate passed")
    for _, name in ipairs({"st.zigbee.device","st.zigbee.messages","st.zigbee.constants"}) do
      local path=package.searchpath(name,package.path)
      local file=path and io.open(path,"r")
      print("H23 SDK source "..name..": "..(file and "available" or "unavailable"))
      if file then
        local remaining=0
        local printed=0
        local n=0
        for line in file:lines() do
          n=n+1
          local lower=line:lower()
          if lower:match("function%s+[%w_%.]+:send%s*%(")
              or lower:match("function%s+[%w_%.]+%.send%s*%(") then remaining=12 end
          if printed<35 and (remaining>0 or lower:find("tx_options",1,true)
              or lower:find("deadline",1,true) or lower:find("expir",1,true)
              or lower:find("cancel",1,true) or lower:find("indirect",1,true)) then
            print(string.format("H23 SDK %s:%d %s",name,n,line))
            printed=printed+1
          end
          if remaining>0 then remaining=remaining-1 end
        end
        file:close()
      end
    end
    local template=require "driver_template"
    local handlers=template.capability_handlers[constants.CAPABILITY.CONFIGURATION]
    assert(handlers.calibrate==nil and handlers.remoteCalibration==nil)
    local runtime=lifecycle.get_state(calibration_probe)
    assert(engine.declare(runtime.engine,3))
    assert(not engine.request(runtime.engine,"calibrate",1))
    assert(not engine.request(runtime.engine,"remoteCalibration",1))
    assert(not zigbee.build_write(calibration_probe,{name="calibrate",value=1,
      endpoint=1,cluster=0xFCC0,manufacturer=0x115F,attr=0x0270,dtype=0x20}))
    local observed=incoming_report(calibration_probe,0xFCC0,
      {{0x0270,data_types.Uint8.ID,1}},0x115F)
    template.zigbee_handlers.global[0xFCC0][0x0A](nil,calibration_probe,observed)
    test.wait_for_events()
    assert(runtime.diagnostics.last_record.classification=="ignored")
    assert(not engine.outstanding(runtime.engine))
    assert(not engine.retry_pending(runtime.engine))
    lifecycle.init(nil,calibration_probe)
    test.wait_for_events()
    runtime=lifecycle.get_state(calibration_probe)
    assert(not engine.outstanding(runtime.engine))
    assert(not engine.retry_pending(runtime.engine))
  end,
  {test_init=function()
    package.loaded["driver_template"]=nil
    calibration_probe=make_device(profile)
    test.mock_device.add_test_device(calibration_probe)
  end}
)

test.run_registered_tests()
