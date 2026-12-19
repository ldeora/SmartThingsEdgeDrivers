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
package.preload["st.zigbee.zdo"] = function()
  return {
    ZdoHeader = function(sequence)
      return { seqno = { value = sequence } }
    end
  }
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
local published_build
event_adapter.publish_diagnostics = function(_, _, _, observed_build)
  published_build = observed_build
  timeout_publications.diagnostics = timeout_publications.diagnostics + 1
end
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
    elseif message.reset_reply then
      assert(saved and saved.diagnostics.reset_experiment.status == "awaiting_response",
        "reset reservation must be persisted before device:send")
    elseif message.time_reply then
      assert(saved and saved.diagnostics.last_time_request.outcome == "reserved",
        "Time reply evidence must be persisted before device:send")
    elseif message.identity_read then
      -- A diagnostic read reserves no transaction slot.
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

-- H34 is an explicit send-now operation and does not consume an
-- unsolicited application wake opportunity.
clock = 200
local hd = device()
local hr = lifecycle.get_state(hd)
assert(engine.request(hr.engine, "sensitivity", 5))
lifecycle.persist(hd, hr)
assert(reporting.request(hr.reporting_experiment, "contact", clock))
local fake_driver = { environment_info = { hub_zigbee_eui = "test" } }
local original_reporting_builder = zigbee.build_reporting_experiment
zigbee.build_reporting_experiment = function()
  return { bind = { body = { zdo_header = { seqno = 34 } } },
    configure = {}, target = reporting.target("contact") }
end
assert(zigbee.send_reporting_experiment(fake_driver, hd, hr, clock))
assert(#hd.sent == 2)
assert(not (hr.engine.config.wake and hr.engine.config.wake.used))
assert(zigbee.send_pending(hd, hr, clock) == nil) -- H34 occupies the transaction slot.
assert(reporting.response(hr.reporting_experiment, {
  endpoint = 1, cluster = 0x0006, command = 0x07,
  direction = "server_to_client", manufacturer = false, global_status = 0
}, clock + 1))
clock = 201
assert(engine.wake(hr.engine, clock))
assert(zigbee.send_pending(hd, hr, clock))
assert(#hd.sent == 3) -- The unused wake remains available to the setting sender.
zigbee.handle_bind_response(fake_driver, hd, {
  body = { zdo_header = { seqno = 34 }, zdo_body = { status = 0x84 } }
})
assert(hr.reporting_experiment.bind_status == 0x84)
assert(hr.diagnostics.last_bind_response.matched == true)
clock = 205
assert(engine.wake(hr.engine, clock))
assert(zigbee.send_pending(hd, hr, clock) == nil) -- The setting transaction is still outstanding.
zigbee.build_reporting_experiment = original_reporting_builder

-- A historical report is not ongoing reliability. An explicit H34 remains
-- available for a target even after one valid native report.
local cd = device()
local cr = lifecycle.get_state(cd)
diagnostics.observe_observation(cr.diagnostics, { kind = "action", report = true }, 210)
assert(diagnostics.has_application_report(cr.diagnostics, "action"))
assert(not diagnostics.has_application_report(cr.diagnostics, "contact"))
assert(reporting.request(cr.reporting_experiment, "contact", 210))
diagnostics.observe_observation(cr.diagnostics, { kind = "contact", report = true }, 211)
assert(engine.wake(cr.engine, 211))
zigbee.build_reporting_experiment = function()
  return { bind = { body = { zdo_header = { seqno = 34 } } },
    configure = {}, target = reporting.target("contact") }
end
clock = 211
assert(zigbee.send_reporting_experiment(fake_driver, cd, cr, 211))
assert(cr.reporting_experiment.status == "awaiting_response")
assert(#cd.sent == 2)
zigbee.build_reporting_experiment = original_reporting_builder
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

-- The explicit diagnostic mode read sends immediately, without an
-- unsolicited wake. It shares the one-outstanding-transaction slot.
clock = 300
local rd = device()
local rr = lifecycle.get_state(rd)
local original_read_builder = zigbee.build_read
zigbee.build_read = function(_, cluster, attribute, manufacturer, endpoint)
  assert(cluster == 0xFCC0 and attribute == 0x0116 and manufacturer == 0x115F and endpoint == 1)
  return {mode_read=true}
end
assert(zigbee.request_mode_read(rd, rr, clock))
assert(#rd.sent == 1)
assert(rr.diagnostics.mode_read.status == "awaiting_response")
assert(not (rr.engine.config.wake and rr.engine.config.wake.used))
assert(zigbee.send_mode_read(rd, rr, clock) == nil)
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
rd.timers[1].callback() -- stale response-timeout callback
assert(rr.diagnostics.mode_read.status == "observed")
rr.reporting_experiment = reporting.new()
assert(zigbee.send_pending(rd, rr, clock) == nil) -- No wake was generated by the read.
assert(#rd.sent == 1)
zigbee.build_read = function() return { mode_read = true } end
local xd = device()
local xr = lifecycle.get_state(xd)
clock = 500
assert(zigbee.request_mode_read(xd, xr, clock))
assert(xr.diagnostics.mode_read.status == "awaiting_response")
assert(#xd.sent == 1)
clock = 560
xd.timers[1].callback()
assert(xr.diagnostics.mode_read.status == "response_timeout")
assert(#xd.sent == 1)
local yd = device()
local yr = lifecycle.get_state(yd)
yd.fail_persist = true
assert(not zigbee.request_mode_read(yd, yr, clock))
assert(yr.diagnostics.mode_read.status == "reservation_failed")
assert(#yd.sent == 0)
assert(not (yr.engine.config.wake and yr.engine.config.wake.used))
-- A failed durable reservation sends nothing and opens no response guard.
zigbee.build_read = original_read_builder
local zd = device()
local zr = lifecycle.get_state(zd)
zigbee.build_read = function() return { mode_read = true } end
assert(zigbee.request_mode_read(zd, zr, clock))
assert(#zd.sent == 1)
local duplicate_read, duplicate_reason = zigbee.request_mode_read(zd, zr, clock)
assert(not duplicate_read and duplicate_reason == "read already active")
assert(#zd.sent == 1)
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

-- Reset replies originate exclusively in a matching fresh report handler.
event_adapter.emit_observations=function() return 0 end
local reset=require "aqara_p100.reset_experiment"
local reset_builder=zigbee.build_reset_reply
zigbee.build_reset_reply=function() return {reset_reply=true,zcl_header={seqno=42}} end
local function reset_frame(value,command,cluster,endpoint,dtype,manufacturer)
  local fc={is_mfg_specific_set=function() return manufacturer~=nil end,
    get_direction=function() return 8 end}
  return {address_header={src_endpoint=endpoint or 1,cluster=cluster or 0},
    body={zcl_header={cmd=command or 0x0A,seqno=42,frame_ctrl=fc,mfg_code=manufacturer},
      zcl_body={attr_records={{attr_id=0xFFF0,data_type=dtype or 0x41,data=value,status=0}}}}}
end
local prefix=string.char(0xAA,0x10,0x05,0x41,0x87)
local exact=reset_frame(prefix)
local function report(d,frame,cmd)
  zigbee.handle_global(nil,d,frame or exact,cmd or 0x0A)
end
local function setup()
  local d=device()
  local r=lifecycle.get_state(d)
  clock=1000
  assert(not zigbee.arm_reset_experiment(d,r,clock))
  report(d)
  assert(#d.sent==0 and r.diagnostics.reset_request_count==1)
  clock=1005
  assert(zigbee.arm_reset_experiment(d,r,clock))
  assert(#d.sent==0)
  return d,r
end
local sd,sr=setup()
report(sd,reset_frame(prefix:sub(1,4)))
report(sd,reset_frame(prefix,0x01),0x01)
report(sd,reset_frame(prefix,0x0A,0,2))
report(sd,reset_frame(prefix,0x0A,0,1,0x42))
report(sd,reset_frame(prefix,0x0A,0,1,0x41,0x1234))
assert(#sd.sent==0 and sr.diagnostics.reset_experiment.status=="armed")
report(sd)
assert(#sd.sent==1 and sr.diagnostics.reset_experiment.status=="awaiting_response")
assert(engine.request(sr.engine,"sensitivity",5))
assert(not zigbee.send_pending(sd,sr,clock))
local read_during_reset, read_reset_reason = zigbee.request_mode_read(sd,sr,clock)
assert(not read_during_reset and read_reset_reason == "reset experiment active")
assert(reporting.request(sr.reporting_experiment,"contact",clock))
assert(not zigbee.send_reporting_experiment(nil,sd,sr,clock))
clock=1010
report(sd)
assert(#sd.sent==1)
clock=1015
sd.timers[2].callback()
assert(sr.diagnostics.reset_experiment.status=="response_timeout")
assert(not zigbee.arm_reset_experiment(sd,sr,clock))
local cd2,cr2=setup()
assert(zigbee.cancel_reset_experiment(cd2,cr2,clock))
report(cd2)
assert(#cd2.sent==0 and cr2.diagnostics.reset_experiment.status=="cancelled")
local td,tr=setup()
td.fail_timer=true
report(td)
assert(#td.sent==0 and tr.diagnostics.reset_experiment.status=="reservation_failed")
assert(not tr.engine.config.wake.used)
local pd,pr=setup()
pd.fail_persist=true
-- Handler's final diagnostic persist can fail too; no radio send may occur.
pcall(report,pd)
assert(#pd.sent==0 and pr.diagnostics.reset_experiment.status=="reservation_failed")
local ud,ur=setup()
ud.fail_send=true
report(ud)
assert(#ud.sent==0 and ur.diagnostics.reset_experiment.send_uncertain)
assert(ur.diagnostics.reset_experiment.status=="awaiting_response")
assert(not zigbee.cancel_reset_experiment(ud,ur,clock))
local ed,er=setup()
clock=1005+reset.ARM_TTL
ed.timers[1].callback()
report(ed)
assert(#ed.sent==0 and er.diagnostics.reset_experiment.status=="arm_expired")
local fd,fr=setup()
assert(engine.request(fr.engine,"sensitivity",5))
assert(engine.wake(fr.engine,clock))
assert(zigbee.send_pending(fd,fr,clock))
clock=clock+5
report(fd)
assert(#fd.sent==1 and fr.diagnostics.reset_experiment.status=="armed")
assert(fr.diagnostics.reset_experiment.last_skipped=="another transaction active")
zigbee.build_reset_reply=reset_builder

-- Unknown global and cluster-specific messages are counted by the
-- SDK fallback, without sensor events, wake accounting or radio sends.
local ud = device()
local function unhandled_rx(cluster, command, direction)
  local frame_ctrl = {
    is_mfg_specific_set = function() return false end,
    get_direction = function() return direction or 0 end
  }
  return {
    address_header = { src_endpoint = 1, cluster = cluster },
    body = { zcl_header = { frame_ctrl = frame_ctrl, cmd = command, seqno = 7 } }
  }
end
local before_unhandled_publications = timeout_publications.diagnostics
zigbee.handle_unhandled(nil, ud, unhandled_rx(0x000A, 0x00, 0))
zigbee.handle_unhandled(nil, ud, unhandled_rx(0x000A, 0x00, 0))
zigbee.handle_unhandled(nil, ud, unhandled_rx(0x0019, 0x01, 0))
zigbee.handle_unhandled(nil, ud, unhandled_rx(0xFCC0, 0x44, 8))
local unhandled_summary = diagnostics.summary(lifecycle.get_state(ud).diagnostics)
assert(unhandled_summary.unhandled_message_count == 4)
assert(unhandled_summary.unhandled_cluster_command_counts["000A/00"] == 2)
assert(unhandled_summary.unhandled_cluster_command_counts["0019/01"] == 1)
assert(unhandled_summary.unhandled_cluster_command_counts["FCC0/44"] == 1)
assert(timeout_publications.diagnostics == before_unhandled_publications + 3,
  "Diagnostics should publish once for each previously unseen cluster/command pair")
assert(not (lifecycle.get_state(ud).engine.config.wake
  and lifecycle.get_state(ud).engine.config.wake.used))
assert(#ud.sent == 0)

-- Repeated fallback is rate-limited with verbose diagnostics, not a wake.
ud.preferences = {verboseDiagnostics=true}
clock = 1000
local old_count = timeout_publications.diagnostics
zigbee.handle_unhandled(nil, ud, unhandled_rx(0x0019,0x01,0))
zigbee.handle_unhandled(nil, ud, unhandled_rx(0x0019,0x01,0))
assert(timeout_publications.diagnostics == old_count+1)
clock = 1006
zigbee.handle_unhandled(nil, ud, unhandled_rx(0x0019,0x01,0))
assert(timeout_publications.diagnostics == old_count+2)
assert(#ud.sent==0)

local function time_rx(seq, direction, ids)
  return {
    address_header={src_endpoint=1,dest_endpoint=1,src_addr=0x2345,dest_addr=0,
      cluster=0x000A,profile=0x0104},
    body={zcl_header={cmd=0,seqno=seq,frame_ctrl={
      get_frame_type=function() return 0 end,
      get_direction=function() return direction or 0 end,
      is_mfg_specific_set=function() return false end}},
      zcl_body={attr_ids=ids or {0,2,5}}}
  }
end
local td=device()
local tr=lifecycle.get_state(td)
assert(engine.request(tr.engine,"sensitivity",7))
clock=1700000000
zigbee.handle_time_read(nil,td,time_rx(1))
assert(#td.sent==0 and tr.engine.config.wake==nil)
assert(tr.diagnostics.last_time_request.outcome=="observed")
td.preferences={experimentalRequestWake=true}
clock=clock+4
zigbee.handle_time_read(nil,td,time_rx(2,8))
assert(#td.sent==0 and tr.diagnostics.last_time_request.outcome=="invalid")
clock=clock+4
zigbee.handle_time_read(nil,td,time_rx(3))
assert(#td.sent==1 and tr.diagnostics.last_time_request.outcome=="setting_submitted")
assert(engine.outstanding(tr.engine) and tr.engine.config.wake.used)
clock=clock+1
zigbee.handle_time_read(nil,td,time_rx(4))
assert(#td.sent==1)

local t2=device()
local t2r=lifecycle.get_state(t2)
assert(engine.request(t2r.engine,"sensitivity",7))
t2.preferences={timeResponsePolicy="utc",experimentalRequestWake=true}
local old_builder=zigbee.build_time_response
zigbee.build_time_response=function(meta, ids, policy, now)
  assert(meta.sequence==5 and ids[1]==0 and policy=="utc")
  return {time_reply=true}
end
clock=clock+10
zigbee.handle_time_read(nil,t2,time_rx(5))
assert(#t2.sent==1 and t2r.diagnostics.last_time_request.outcome=="submitted")
assert(t2r.engine.config.wake.used and not engine.outstanding(t2r.engine))
assert(not zigbee.send_pending(t2,t2r,clock))
clock=clock+1
zigbee.handle_time_read(nil,t2,time_rx(5))
assert(#t2.sent==1 and t2r.diagnostics.last_time_request.outcome=="duplicate")
zigbee.build_time_response=old_builder

-- Invalid civil clock never reaches the builder or radio, and does not
-- fall through to a pending setting even when both experiments are enabled.
local invalid_time_device=device()
local it=lifecycle.get_state(invalid_time_device)
invalid_time_device.preferences={timeResponsePolicy="utc",experimentalRequestWake=true}
assert(engine.request(it.engine,"sensitivity",7))
local saved_time_now=zigbee.time_now
zigbee.time_now=function() return 1704067199 end
local builder_called=false
zigbee.build_time_response=function() builder_called=true; error("must not build") end
clock=clock+10
zigbee.handle_time_read(nil,invalid_time_device,time_rx(6))
assert(not builder_called and #invalid_time_device.sent==0)
assert(it.diagnostics.last_time_request.outcome=="invalid_clock")
assert(not engine.outstanding(it.engine))
zigbee.time_now=saved_time_now
zigbee.build_time_response=old_builder

-- Extra decoded-report wake is opt-in. The report remains unclassified
-- and cannot fabricate an application event or a valid application report.
local function extra_report(d, cluster, attr, options)
  options=options or {}
  local cmd=options.command or 0x0A
  local frame={address_header={src_endpoint=options.endpoint or 1,cluster=cluster},
    body={zcl_header={cmd=cmd,seqno=42,frame_ctrl={
      is_mfg_specific_set=function() return options.manufacturer~=nil end,
      get_direction=function() return options.direction or 8 end},
      mfg_code=options.manufacturer},zcl_body={attr_records={
        {attr_id=attr,data_type=options.dtype or 0x20,data=options.value or 25,status=0}}}}}
  zigbee.handle_global(nil,d,frame,cmd)
end
local extra=device()
local xr=lifecycle.get_state(extra)
assert(engine.request(xr.engine,"sensitivity",7))
clock=clock+10
extra_report(extra,0,1)
assert(#extra.sent==0 and xr.engine.config.wake==nil)
extra.preferences={experimentalRequestWake=true}
extra_report(extra,0,1,{command=1})
extra_report(extra,0,1,{manufacturer=0x1234})
extra_report(extra,0,1,{direction=0})
extra_report(extra,0,1,{endpoint=3})
extra_report(extra,0,0xFFF0)
extra_report(extra,0xFCC0,0x00FC)
extra_report(extra,6,0,{dtype=0x20})
assert(#extra.sent==0 and xr.engine.config.wake==nil)
extra_report(extra,0,1)
assert(#extra.sent==1 and engine.outstanding(xr.engine))
assert(xr.diagnostics.experimental_report_wake_count==1)
assert(xr.diagnostics.last_application_report_at==nil)
assert(xr.diagnostics.last_application_event==nil)
clock=clock+1
extra_report(extra,0x000C,0x0055,{endpoint=2})
assert(#extra.sent==1)
local analog=device()
analog.preferences={experimentalRequestWake=true}
local an=lifecycle.get_state(analog)
assert(engine.request(an.engine,"sensitivity",7))
clock=clock+10
extra_report(analog,0x000C,0x0055,{endpoint=2,dtype=0x39,value=1.5})
assert(#analog.sent==1 and an.diagnostics.last_application_report_at==nil)

-- Firmware identity read: one Basic read per doConfigure, guarded against a
-- duplicate lifecycle event. Failures are recorded and never looped.
local old_identity_builder=zigbee.build_identity_read
zigbee.build_identity_read=function() return { identity_read=true } end
local idd=device()
local idr=lifecycle.get_state(idd)
clock=clock+100
local id_sent,id_outcome=zigbee.send_identity_read(idd,idr,clock)
assert(id_sent==true and id_outcome=="submitted" and #idd.sent==1)
assert(idr.diagnostics.identity_read.count==1)
assert(idd.fields[constants.FIELD.PERSISTED].diagnostics.identity_read.outcome=="submitted")
assert(zigbee.send_identity_read(idd,idr,clock+5)==nil and #idd.sent==1)
assert(zigbee.send_identity_read(idd,idr,clock+15)==nil and #idd.sent==1)
clock=clock+30
assert(zigbee.send_identity_read(idd,idr,clock)==true and #idd.sent==2)
assert(idr.diagnostics.identity_read.count==2)
idd.fail_send=true
clock=clock+30
id_sent,id_outcome=zigbee.send_identity_read(idd,idr,clock)
assert(id_sent==false and id_outcome=="send_uncertain" and #idd.sent==2)
idd.fail_send=nil
zigbee.build_identity_read=function() error("no SDK device") end
clock=clock+30
id_sent,id_outcome=zigbee.send_identity_read(idd,idr,clock)
assert(id_sent==false and id_outcome=="build_failed" and #idd.sent==2)
assert(idr.diagnostics.identity_read.count==4)
zigbee.build_identity_read=function() return { identity_read=true } end

local function basic_response(d, records, options)
  options=options or {}
  local frame={address_header={src_endpoint=options.endpoint or 1,cluster=0x0000},
    body={zcl_header={cmd=0x01,seqno=43,mfg_code=options.manufacturer,frame_ctrl={
      is_mfg_specific_set=function() return options.manufacturer~=nil end,
      get_direction=function() return 8 end}},zcl_body={attr_records=records}}}
  zigbee.handle_global(nil,d,frame,0x01)
end
local unrelated_build={{attr_id=0x4000,data_type=0x42,data="0.0.0_9999",status=0}}
basic_response(idd,unrelated_build)
assert(idr.diagnostics.identity_read.statuses==nil and published_build==nil)
assert(diagnostics.describe_identity_read(idr.diagnostics):match("build_failed @%d+$"))
local answer=device()
local ans=lifecycle.get_state(answer)
assert(engine.request(ans.engine,"sensitivity",7))
clock=clock+100
assert(zigbee.send_identity_read(answer,ans,clock)==true)
-- The hub's own model read is not an answer to the identity read.
basic_response(answer,{{attr_id=0x0005,data_type=0x42,data="lumi.vibration.agl002",status=0}})
assert(ans.diagnostics.identity_read.statuses==nil)
-- Neither is a response from another endpoint.
basic_response(answer,{{attr_id=0x4000,data_type=0x42,data="0.0.0_9999",status=0}},{endpoint=2})
assert(ans.diagnostics.identity_read.statuses==nil)
clock=clock+2
basic_response(answer,{
  {attr_id=0x4000,data_type=0x42,data="0.0.0_0025",status=0},
  {attr_id=0x0006,status=0x86},
  {attr_id=0x0002,data_type=0x20,data=2,status=0},
  {attr_id=0x0003,data_type=0x20,data=1,status=0}})
local answered=ans.diagnostics.identity_read
assert(answered.statuses["4000"]==0 and answered.statuses["0006"]==0x86)
assert(answered.response_at==clock)
assert(ans.diagnostics.firmware.software_build_id=="0.0.0_0025")
assert(published_build=="0.0.0_0025" and answered.values["4000"]==published_build)
assert(ans.diagnostics.firmware.stack_version==2 and ans.diagnostics.firmware.hardware_version==1)
-- A read response never wakes the sensor for a queued setting or counts as
-- a valid application report.
assert(#answer.sent==1 and ans.engine.config.wake==nil)
assert(ans.diagnostics.last_application_report_at==nil)
assert(answer.fields[constants.FIELD.PERSISTED].diagnostics.identity_read.statuses["4000"]==0)
local original=diagnostics.describe_identity_read(ans.diagnostics)
clock=clock+1
basic_response(answer,unrelated_build,{endpoint=2})
assert(published_build==nil and diagnostics.describe_identity_read(ans.diagnostics)==original)
basic_response(answer,unrelated_build,{manufacturer=0x1234})
assert(published_build==nil and diagnostics.describe_identity_read(ans.diagnostics)==original)
assert(ans.diagnostics.firmware.software_build_id=="0.0.0_0025")
basic_response(answer,{{attr_id=0x0003,data_type=0x20,data=3,status=0}})
assert(published_build==nil, "a partial response must not republish a previous build as live")
clock=clock+30
assert(zigbee.send_identity_read(answer,ans,clock)==true)
basic_response(answer,{{attr_id=0x4000,data_type=0x20,data=4,status=0}})
local invalid=diagnostics.describe_identity_read(ans.diagnostics)
assert(published_build==nil and invalid:find("SW build=invalid",1,true),invalid)
assert(ans.diagnostics.firmware.software_build_id=="0.0.0_0025")
assert(ans.diagnostics.identity_read.values["4000"]==nil)
-- A late response outside the window is not attributed to the read.
local late=device()
local lr=lifecycle.get_state(late)
clock=clock+100
assert(zigbee.send_identity_read(late,lr,clock)==true)
clock=clock+diagnostics.IDENTITY_RESPONSE_WINDOW+1
basic_response(late,{{attr_id=0x4000,data_type=0x42,data="0.0.0_0025",status=0}})
assert(lr.diagnostics.identity_read.statuses==nil and published_build==nil)
zigbee.build_identity_read=old_identity_builder
print("Aqara P100 bounded sender tests passed")
