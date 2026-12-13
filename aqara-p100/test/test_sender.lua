package.path = "src/?.lua;" .. package.path

local clock = 0
package.preload["log"] = function()
  return { info = function() end, warn = function() end, debug = function() end }
end
package.preload["st.capabilities"] = function() return {} end
package.preload["st.zigbee.cluster_base"] = function()
  return { configure_reporting = function() return {} end }
end
package.preload["st.zigbee.device_management"] = function()
  return { build_bind_request = function() return {} end }
end

package.preload["st.zigbee.data_types"] = function() return {} end
package.preload["cosock"] = function()
  return { socket = { gettime = function() return clock end } }
end

local constants = require "aqara_p100.constants"
local engine = require "aqara_p100.engine"
local lifecycle = require "aqara_p100.lifecycle"
local diagnostics = require "aqara_p100.diagnostics"
local event_adapter = require "aqara_p100.event_adapter"
local zigbee = require "aqara_p100.zigbee"
local reporting = require "aqara_p100.reporting_experiment"
local mode_read = require "aqara_p100.mode_read"

event_adapter.publish_configuration = function() end
local timeout_publications = { mode = 0, diagnostics = 0 }
event_adapter.publish_mode = function() timeout_publications.mode = timeout_publications.mode + 1 end
event_adapter.publish_diagnostics = function() timeout_publications.diagnostics = timeout_publications.diagnostics + 1 end
zigbee.build_write = function(device, setting)
  return { zcl_header = { seqno = 0x42 }, setting = setting }
end

local function device()
  local d = { fields = {}, timers = {}, sent = {} }
  d.thread = {}
  function d.thread:call_with_delay(delay, callback)
    if d.fail_timer then error("timer unavailable") end
    d.timers[#d.timers + 1] = { delay = delay, callback = callback }
    return #d.timers
  end
  function d:get_field(key) return self.fields[key] end
  function d:set_field(key, value, options)
    if key == constants.FIELD.PERSISTED and options and options.persist and self.fail_persist then
      error("persistence unavailable")
    end
    self.fields[key] = value
  end
  function d:send(message)
    local saved = self.fields[constants.FIELD.PERSISTED]
    if message.setting then
      local entry = saved and saved.engine and saved.engine.config.entries[message.setting.name]
      assert(entry and entry.attempts >= 1, "reservation must be persisted before device:send")
    elseif message.mode_read then
      assert(saved and saved.diagnostics.mode_read.status == "awaiting_response",
        "read reservation must be persisted before device:send")
    else
      assert(saved and saved.reporting_experiment.status == "reserved",
        "H34 reservation must be persisted before device:send")
    end
    if self.fail_send then error("local send failed") end
    self.sent[#self.sent + 1] = message
  end
  return d
end

local function prepare(d, name, value, now)
  local runtime = lifecycle.get_state(d)
  assert(engine.request(runtime.engine, name, value))
  assert(engine.wake(runtime.engine, now))
  lifecycle.persist(d, runtime)
  return runtime
end

local function success_response(tx)
  return {
    endpoint = tx.endpoint, cluster = tx.cluster, manufacturer = tx.manufacturer,
    sequence = 0xA7, direction = "server_to_client", command = 0x04,
    records = { { status = 0 } }
  }
end

clock = 0
local d = device()
local runtime = prepare(d, "sensitivity", 5, 0)
local tx, status = zigbee.send_pending(d, runtime, 0)
assert(tx and status == "sent")
assert(tx.name == "sensitivity" and tx.attempt == 1)
assert(#d.sent == 1)
assert(#d.timers == 1 and d.timers[1].delay == engine.RESPONSE_TIMEOUT)
assert(d.fields[constants.FIELD.PERSISTED].engine.config.entries.sensitivity.attempts == 1)

-- The diagnostics record one matching response, then keeps a later
-- same-signature unmatched response visible without counting it as a match.
local response_diagnostics = diagnostics.new()
diagnostics.observe_write(response_diagnostics, tx, 0, "sent")
local response_meta = {
  endpoint = tx.endpoint, cluster = tx.cluster,
  manufacturer = tx.manufacturer, command = 0x04, sequence = 0xA7
}
diagnostics.observe_message(response_diagnostics, response_meta, 1, 0)
diagnostics.observe_response(response_diagnostics, success_response(tx), "acknowledged", tx)
diagnostics.observe_message(response_diagnostics, response_meta, 2, 0)
diagnostics.observe_response(response_diagnostics, success_response(tx), "unmatched", nil)
assert(response_diagnostics.last_write.matching_response_count == 1)
assert(response_diagnostics.last_write.unmatched_same_signature_count == 1)
assert(response_diagnostics.last_response.matched == false)
assert(response_diagnostics.last_response.result == "unmatched")

-- Timeout releases the slot but does not schedule an autonomous retransmission.
clock = engine.RESPONSE_TIMEOUT
d.timers[1].callback()
assert(runtime.engine.config.outstanding == nil)
assert(engine.status(runtime.engine, "sensitivity") == "pending")
assert(#d.sent == 1)
assert(d.fields[constants.FIELD.PERSISTED].diagnostics.last_write.status == "timeout")
assert(timeout_publications.mode == 1, "timeout must republish resolved operating mode")
assert(timeout_publications.diagnostics == 1, "timeout must refresh H35 diagnostics")

-- A late callback from an older transaction cannot expire a newer transaction.
clock = 0
local d2 = device()
local r2 = prepare(d2, "sensitivity", 5, 0)
local first = assert(zigbee.send_pending(d2, r2, 0))
local _, ack_status = engine.response(r2.engine, success_response(first), 1)
assert(ack_status == "acknowledged")
assert(engine.request(r2.engine, "reportInterval", 60))
assert(engine.wake(r2.engine, 4))
lifecycle.persist(d2, r2)
local second = assert(zigbee.send_pending(d2, r2, 4))
assert(second.name == "reportInterval")
clock = 10
d2.timers[1].callback()
assert(r2.engine.config.outstanding and r2.engine.config.outstanding.name == "reportInterval")
clock = 14
d2.timers[2].callback()
assert(r2.engine.config.outstanding == nil)

-- A local send exception is uncertain, consumes the attempt and keeps the guard.
clock = 0
local d3 = device()
d3.fail_send = true
local r3 = prepare(d3, "sensitivity", 5, 0)
local failed, failure = zigbee.send_pending(d3, r3, 0)
assert(failed == nil and failure == "local send uncertain")
assert(#d3.sent == 0)
assert(r3.engine.config.outstanding == nil)
assert(r3.engine.config.durable.entries.sensitivity.attempts == 1)
assert(r3.engine.config.durable.response_guard["01/FCC0/115F"] ~= nil)

-- No timer or failed timer scheduling means no reservation and no radio send.
clock = 0
local d4 = device()
local r4 = prepare(d4, "sensitivity", 5, 0)
r4.engine.mode = { mode = 3, source = "inferred-live-report", observed = 3, conflict = false, transition = nil }
d4.fail_timer = true
local no_timer, timer_reason = zigbee.send_pending(d4, r4, 0)
assert(no_timer == nil and timer_reason == "timeout timer unavailable")
assert(r4.engine.config.outstanding == nil)
assert(r4.engine.config.durable.entries.sensitivity.attempts == 0)
assert(r4.engine.mode.source == "inferred-live-report",
  "timer rollback must preserve live inferred mode")
assert(r4.engine.config.wake ~= nil, "timer rollback must preserve the live wake opportunity")
assert(#d4.sent == 0)

-- A failed durable reservation prevents sending and restores the old state.
clock = 0
local d5 = device()
local r5 = prepare(d5, "sensitivity", 5, 0)
r5.engine.mode = { mode = 3, source = "inferred-live-report", observed = 3, conflict = false, transition = nil }
d5.fail_persist = true
local no_persist, persist_reason = zigbee.send_pending(d5, r5, 0)
assert(no_persist == nil and persist_reason == "reservation persistence failed")
assert(r5.engine.config.outstanding == nil)
assert(r5.engine.config.durable.entries.sensitivity.attempts == 0)
assert(r5.engine.mode.source == "inferred-live-report",
  "reservation rollback must preserve live inferred mode")
assert(r5.engine.config.wake ~= nil, "reservation rollback must preserve the live wake opportunity")
assert(#d5.sent == 0)

-- There is no global write switch: an explicitly changed preference
-- is eligible for sending, while preserve/default preferences create no intent.
assert(constants.WRITE_SENDER_ENABLED == nil)
clock = 0
local d6 = device()
local r6 = lifecycle.get_state(d6)
assert(engine.next(r6.engine, 0) == nil)
local no_default, no_default_reason = zigbee.send_pending(d6, r6, 0)
assert(no_default == nil and no_default_reason == "no wake")
assert(#d6.sent == 0)

-- One H34 operation (bind + configure) consumes the shared wake budget.
clock = 200
local hd = device()
local hr = prepare(hd, "sensitivity", 5, clock)
assert(reporting.request(hr.reporting_experiment, "contact", clock))
local fake_driver = { environment_info = { hub_zigbee_eui = "test" } }
local original_reporting_builder = zigbee.build_reporting_experiment
zigbee.build_reporting_experiment = function()
  return { bind = { body = { zdo_header = { seqno = 34 } } },
    configure = {}, target = reporting.target("contact") }
end
assert(zigbee.send_reporting_experiment(fake_driver, hd, hr, clock))
assert(#hd.sent == 2)
assert(hr.engine.config.wake.used)
assert(zigbee.send_pending(hd, hr, clock) == nil)
assert(reporting.response(hr.reporting_experiment, {
  endpoint = 1, cluster = 0x0006, command = 0x07,
  direction = "server_to_client", manufacturer = false, global_status = 0
}, clock + 1))
clock = 201
assert(engine.wake(hr.engine, clock))
assert(zigbee.send_pending(hd, hr, clock) == nil)
assert(#hd.sent == 2)
zigbee.handle_bind_response(fake_driver, hd, {
  body = { zdo_header = { seqno = 34 }, zdo_body = { status = 0x84 } }
})
assert(hr.reporting_experiment.bind_status == 0x84)
assert(hr.diagnostics.last_bind_response.matched == true)
clock = 205
assert(engine.wake(hr.engine, clock))
assert(zigbee.send_pending(hd, hr, clock))
assert(#hd.sent == 3)

-- Native reports are retained per target, and a queued target is canceled
-- if its report arrives before transmission.
local cd = device()
local cr = lifecycle.get_state(cd)
diagnostics.observe_observation(cr.diagnostics, { kind = "action", report = true }, 210)
assert(diagnostics.has_application_report(cr.diagnostics, "action"))
assert(not diagnostics.has_application_report(cr.diagnostics, "contact"))
assert(reporting.request(cr.reporting_experiment, "contact", 210))
diagnostics.observe_observation(cr.diagnostics, { kind = "contact", report = true }, 211)
assert(engine.wake(cr.engine, 211))
assert(zigbee.send_reporting_experiment(fake_driver, cd, cr, 211) == nil)
assert(cr.reporting_experiment.status == "not_applicable")
assert(#cd.sent == 0)
assert(diagnostics.has_application_report(cr.diagnostics, "action"))

-- Local builder failures cannot leave the whole setting sender blocked.
local bd = device()
local br = prepare(bd, "sensitivity", 5, 220)
assert(reporting.request(br.reporting_experiment, "contact", 220))
zigbee.build_reporting_experiment = function() error("builder failure") end
assert(zigbee.send_reporting_experiment(fake_driver, bd, br, 220) == nil)
assert(br.reporting_experiment.status == "failed")
assert(not reporting.is_busy(br.reporting_experiment))
assert(#bd.sent == 0)
assert(zigbee.send_pending(bd, br, 220))
zigbee.build_reporting_experiment = original_reporting_builder

-- The explicit mode read never sends from the command, and shares the
-- same wake/transaction budget as normal writes and H34.
clock = 300
local rd = device()
local rr = lifecycle.get_state(rd)
local original_read_builder = zigbee.build_read
zigbee.build_read = function(_, cluster, attribute, manufacturer, endpoint)
  assert(cluster == 0xFCC0 and attribute == 0x0116 and manufacturer == 0x115F and endpoint == 1)
  return {mode_read=true}
end
assert(zigbee.request_mode_read(rd, rr, clock))
assert(#rd.sent == 0)
assert(zigbee.send_mode_read(rd, rr, clock) == nil)
assert(engine.wake(rr.engine, clock))
assert(zigbee.send_mode_read(rd, rr, clock))
assert(#rd.sent == 1)
assert(rr.engine.config.wake.used)
assert(engine.request(rr.engine, "sensitivity", 5))
assert(zigbee.send_pending(rd, rr, clock) == nil)
assert(reporting.request(rr.reporting_experiment, "contact", clock))
assert(zigbee.send_reporting_experiment(fake_driver, rd, rr, clock) == nil)
clock = 301
assert(mode_read.response(rr.diagnostics.mode_read, {
  endpoint=1, cluster=0xFCC0, attribute=0x0116, command=0x01,
  direction="server_to_client", manufacturer=false, status=0, dtype=0x20, value=5
}, clock))
assert(not zigbee.request_mode_read(rd, rr, clock))
rd.timers[1].callback() -- stale queue timer
assert(rr.diagnostics.mode_read.status == "observed")
assert(zigbee.send_pending(rd, rr, clock) == nil)
assert(#rd.sent == 1)
local xd = device()
local xr = lifecycle.get_state(xd)
clock = 500
assert(zigbee.request_mode_read(xd, xr, clock))
clock = 560
xd.timers[1].callback()
assert(xr.diagnostics.mode_read.status == "request_expired")
assert(#xd.sent == 0)
local yd = device()
local yr = lifecycle.get_state(yd)
assert(zigbee.request_mode_read(yd, yr, clock))
assert(engine.wake(yr.engine, clock))
yd.fail_persist = true
assert(not zigbee.send_mode_read(yd, yr, clock))
assert(#yd.sent == 0 and not yr.engine.config.wake.used)
-- Failed reservation is not a frame-construction failure and must restore
-- the live wake, without a send or response guard.
local zd = device()
local zr = lifecycle.get_state(zd)
assert(zigbee.request_mode_read(zd, zr, clock))
assert(engine.wake(zr.engine, clock))
local original_reserve = mode_read.reserve
mode_read.reserve = function() return false end
local sent, reserve_reason = zigbee.send_mode_read(zd, zr, clock)
mode_read.reserve = original_reserve
assert(not sent and reserve_reason == "reservation_failed")
assert(zr.diagnostics.mode_read.status == "reservation_failed")
assert(zr.diagnostics.mode_read.guard_until == nil)
assert(#zd.sent == 0 and not zr.engine.config.wake.used)
zigbee.build_read = original_read_builder

-- A mode change transmitted on the same wake invalidates the pairing
-- without inventing an inactive event; settings retain their own send path.
local accel_device = device()
accel_device.preferences = {experimentalAcceleration=true}
local ar = lifecycle.get_state(accel_device)
assert(engine.declare(ar.engine,5))
lifecycle.sync_acceleration(accel_device,ar)
local acceleration = require "aqara_p100.acceleration"
assert(acceleration.commit(ar.diagnostics.acceleration,"active",clock))
assert(ar.diagnostics.acceleration.active_since ~= nil)
assert(engine.request(ar.engine,"deviceMode",3))
assert(engine.wake(ar.engine,clock))
assert(zigbee.send_pending(accel_device,ar,clock))
lifecycle.sync_acceleration(accel_device,ar)
assert(ar.engine.mode.transition)
assert(ar.diagnostics.acceleration.phase == nil)
assert(ar.diagnostics.acceleration.active_since == nil)
assert(ar.diagnostics.acceleration.last_value == "active")
assert(#accel_device.sent == 1)

print("Aqara P100 bounded sender tests passed")
