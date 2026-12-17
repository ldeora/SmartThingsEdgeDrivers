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
-- Time-reply builders; the sender tests below never build a Time reply.
for _, name in ipairs({ "st.zigbee.zcl", "st.zigbee.messages", "st.zigbee.constants",
    "st.zigbee.zcl.frame_ctrl", "st.zigbee.zcl.global_commands.read_attribute_response" }) do
  package.preload[name] = function() return {} end
end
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
    elseif message.reset_reply then
      assert(saved and saved.diagnostics.reset_experiment.status == "awaiting_response",
        "reset reservation must be persisted before device:send")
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
-- A supervised arm is used when present; otherwise a matched request arms
-- a one-shot automatic reply.
event_adapter.emit_observations=function() return 0 end
local reset=require "aqara_p100.reset_experiment"
local reset_builder=zigbee.build_reset_reply
zigbee.build_reset_reply=function() return {reset_reply=true,zcl_header={seqno=42}} end
local function reset_frame(value,command,cluster,endpoint,dtype,manufacturer)
  local fc={is_mfg_specific_set=function() return manufacturer~=nil end,
    is_cluster_specific_set=function() return false end,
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
  -- A prior passive observation (for example while another transaction
  -- held the slot) allows the supervised arm.
  r.diagnostics.reset_request_count=1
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
-- Cancelling the supervised arm does not stop the automatic reply.
local cd2,cr2=setup()
assert(zigbee.cancel_reset_experiment(cd2,cr2,clock))
report(cd2)
assert(#cd2.sent==1 and cr2.diagnostics.reset_experiment.status=="awaiting_response")
assert(cr2.diagnostics.reset_experiment.automatic==true)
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
assert(er.diagnostics.reset_experiment.status=="arm_expired")
report(ed)
assert(#ed.sent==1 and er.diagnostics.reset_experiment.automatic==true)
local fd,fr=setup()
assert(engine.request(fr.engine,"sensitivity",5))
assert(engine.wake(fr.engine,clock))
assert(zigbee.send_pending(fd,fr,clock))
clock=clock+5
report(fd)
assert(#fd.sent==1 and fr.diagnostics.reset_experiment.status=="armed")
assert(fr.diagnostics.reset_experiment.last_skipped=="another transaction active")

-- Automatic reply: first matched request is answered at once; a repeat
-- inside the late-response guard is skipped; a later one is answered.
local ad=device()
local ar2=lifecycle.get_state(ad)
clock=3000
report(ad)
local auto=ar2.diagnostics.reset_experiment
assert(#ad.sent==1 and ad.sent[1].reset_reply)
assert(auto.status=="awaiting_response" and auto.automatic==true)
assert(ar2.diagnostics.reset_request_count==1)
zigbee.handle_global(nil,ad,{address_header={src_endpoint=1,cluster=0},
  body={zcl_header={cmd=0x04,seqno=43,frame_ctrl={is_mfg_specific_set=function() return true end,
    is_cluster_specific_set=function() return false end,
    get_direction=function() return 8 end},mfg_code=0x115F},
    zcl_body={attr_records={{status=0}}}}},0x04)
assert(auto.status=="acknowledged")
clock=3000+reset.GUARD-1
report(ad)
assert(#ad.sent==1 and auto.last_skipped=="late response guard")
clock=3000+reset.GUARD+5
report(ad)
assert(#ad.sent==2 and ar2.diagnostics.reset_experiment.automatic==true)
assert(ar2.diagnostics.reset_experiment.status=="awaiting_response")
assert(reset.describe(ar2.diagnostics.reset_experiment,3,clock):find("(automatic reply)",1,true))
-- With a setting write in flight the automatic arm is withdrawn, not left
-- armed for a later request.
local bd=device()
local br=lifecycle.get_state(bd)
clock=4000
assert(engine.request(br.engine,"sensitivity",5))
assert(engine.wake(br.engine,clock))
assert(zigbee.send_pending(bd,br,clock))
clock=4005
report(bd)
assert(#bd.sent==1 and br.diagnostics.reset_experiment.status=="cancelled")
assert(br.diagnostics.reset_experiment.last_skipped=="another transaction active")
zigbee.build_reset_reply=reset_builder

-- Unknown global and cluster-specific messages are counted by the SDK
-- fallback, without sensor events or radio sends when nothing is queued.
local ud = device()
local function unhandled_rx(cluster, command, direction, cluster_specific)
  local frame_ctrl = {
    is_mfg_specific_set = function() return false end,
    is_cluster_specific_set = function() return cluster_specific == true end,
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

-- An unsolicited unhandled frame releases one queued setting; a response
-- (Default Response) never does.
local qd = device()
local qr = lifecycle.get_state(qd)
clock = 5000
assert(engine.request(qr.engine, "sensitivity", 5))
zigbee.handle_unhandled(nil, qd, unhandled_rx(0x0003, 0x0B, 8))
assert(#qd.sent == 0, "a response must not open a wake")
clock = 5010
zigbee.handle_unhandled(nil, qd, unhandled_rx(0x0019, 0x01, 0, true))
assert(#qd.sent == 1 and qd.sent[1].setting.name == "sensitivity")
-- The same burst does not release a second send.
zigbee.handle_unhandled(nil, qd, unhandled_rx(0x0019, 0x01, 0, true))
assert(#qd.sent == 1)

-- An unrecognized report (no classified record) still releases queued work.
local rd = device()
local rr = lifecycle.get_state(rd)
clock = 6000
assert(engine.request(rr.engine, "sensitivity", 7))
zigbee.handle_global(nil, rd, {
  address_header = { src_endpoint = 1, cluster = 0xFCC0 },
  body = { zcl_header = { cmd = 0x0A, seqno = 9, mfg_code = 0x115F, frame_ctrl = {
      is_mfg_specific_set = function() return true end,
      is_cluster_specific_set = function() return false end,
      get_direction = function() return 8 end } },
    zcl_body = { attr_records = { { attr_id = 0x0999, data_type = 0x20, data = 1 } } } }
}, 0x0A)
assert(#rd.sent == 1 and rd.sent[1].setting.value == 7)

-- Time read: answered immediately with the request's sequence, then the
-- same frame releases one queued setting.
local time_server = require "aqara_p100.time_server"
local time_responses = {}
local time_builder = zigbee.build_time_response
zigbee.build_time_response = function(device, request, records)
  time_responses[#time_responses + 1] = { request = request, records = records }
  return { time_reply = true }
end
local function time_rx(ids, manufacturer)
  local list = {}
  for i, id in ipairs(ids) do list[i] = { value = id } end
  return {
    address_header = { src_endpoint = 1, cluster = 0x000A, dest_endpoint = 1 },
    body = { zcl_header = { cmd = 0x00, seqno = 0x31, mfg_code = manufacturer, frame_ctrl = {
        is_mfg_specific_set = function() return manufacturer ~= nil end,
        is_cluster_specific_set = function() return false end,
        get_direction = function() return 0 end } },
      zcl_body = { attr_ids = list } }
  }
end
local td2 = device()
local original_send = td2.send
function td2:send(message)
  if message.time_reply then self.sent[#self.sent + 1] = message return end
  return original_send(self, message)
end
local tr2 = lifecycle.get_state(td2)
assert(engine.request(tr2.engine, "sensitivity", 3))
clock = 1766000000
zigbee.handle_time_read(nil, td2, time_rx({ 0x0000, 0x0002, 0x0005 }))
assert(#td2.sent == 2 and td2.sent[1].time_reply and td2.sent[2].setting)
local answered = time_responses[1]
assert(answered.request.sequence == 0x31 and answered.request.endpoint == 1)
assert(answered.request.hub_endpoint == 1)
assert(#answered.records == 3)
assert(answered.records[1].value == 1766000000 - time_server.ZIGBEE_EPOCH)
local time_summary = diagnostics.summary(tr2.diagnostics)
assert(time_summary.time_read_count == 1)
assert(time_summary.last_time_read.result == "answered")
assert(time_summary.last_time_read.attributes[3] == 0x0005)
-- A manufacturer-specific Time read is not ours to answer.
zigbee.handle_time_read(nil, td2, time_rx({ 0x0000 }, 0x115F))
assert(#time_responses == 1 and #td2.sent == 2)
assert(diagnostics.summary(tr2.diagnostics).unhandled_cluster_command_counts["000A/00"] == 1)
-- An unset hub clock sends no reply.
clock = 1000
zigbee.handle_time_read(nil, td2, time_rx({ 0x0000 }))
assert(#time_responses == 1)
assert(diagnostics.summary(tr2.diagnostics).last_time_read.result == "hub clock invalid")
zigbee.build_time_response = time_builder

print("Aqara P100 bounded sender tests passed")
