package.path = "src/?.lua;" .. package.path

local reporting = require "aqara_p100.reporting_experiment"

local function eq(actual, expected, label)
  assert(actual == expected,
    (label or "value") .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
end

local state = reporting.new()
eq(reporting.status(state), "not_started")
eq(reporting.is_busy(state), false)
local accepted, reason = reporting.request(state, "contact", 1)
eq(accepted, true)
eq(reporting.status(state), "queued")
eq(reporting.is_busy(state), true)
local duplicate, duplicate_reason = reporting.request(state, "action", 2)
eq(duplicate, nil)
eq(duplicate_reason, "H34 experiment already active")

local target = reporting.target("contact")
eq(target.cluster, 0x0006)
eq(target.attribute, 0x0000)
eq(target.data_type, 0x10)
eq(target.reportable_change, nil)

local reservation = assert(reporting.reserve(state, 3))
eq(reservation.target.cluster, 0x0006)
eq(reservation.deadline, 3 + reporting.RESPONSE_TIMEOUT)
eq(reporting.status(state), "reserved")
eq(reporting.rollback_reservation(state, reservation), true)
eq(reporting.status(state), "queued")

reservation = assert(reporting.reserve(state, 4))
eq(reporting.mark_sent(state, reservation, 4), true)
eq(reporting.status(state), "awaiting_response")

local wrong_cluster, wrong_reason = reporting.response(state, {
  endpoint = 1, cluster = 0x0101, command = 0x07,
  direction = "server_to_client", manufacturer = false, global_status = 0
}, 5)
eq(wrong_cluster, nil)
eq(wrong_reason, "H34 response metadata mismatch")
eq(reporting.status(state), "awaiting_response")

assert(not reporting.response(state, {
  endpoint=1, cluster=0x0006, command=7, direction="server_to_client",
  manufacturer=0x115F, global_status=0
}, 5))
local success, success_status = reporting.response(state, {
  endpoint = 1, cluster = 0x0006, command = 0x07,
  direction = "server_to_client", manufacturer = false,
  sequence = 0x55, global_status = 0
}, 5)
eq(success, true)
eq(success_status, "acknowledged")
eq(state.response_status, 0)
eq(state.response_attribute, 0x0000)
eq(state.response_sequence, 0x55)
eq(reporting.is_busy(state), false)

local replay, replay_reason = reporting.request(state, "contact", 6)
eq(replay, nil)
eq(replay_reason, "H34 waiting for late response guard")
state.bind_sequence = 0x22
eq(reporting.bind_response(state, 0x23, 0, 6), false)
eq(reporting.bind_response(state, 0x22, 0x84, 6), true)
eq(state.bind_status, 0x84)
eq(reporting.bind_response(state, 0x22, 0, 7), false)
local early_target, early_target_reason = reporting.request(state, "action", 7)
eq(early_target, nil)
eq(early_target_reason, "H34 waiting for late response guard")
assert(reporting.request(state, "action", 4 + reporting.RESPONSE_TIMEOUT + reporting.LATE_GUARD))
eq(reporting.result(state, "contact").status, "acknowledged")
eq(reporting.result(state, "contact").bind_status, 0x84)
local early, early_reason = reporting.reserve(state, 7)
eq(early, nil)
eq(early_reason, "H34 waiting for late response guard")
local next_token = assert(reporting.reserve(state, 4 + reporting.RESPONSE_TIMEOUT + reporting.LATE_GUARD))
eq(next_token.target.name, "action")
assert(reporting.mark_sent(state, next_token, next_token.deadline - reporting.RESPONSE_TIMEOUT))
eq(reporting.expire(state, next_token.deadline, reservation), nil)
eq(reporting.status(state), "awaiting_response")
eq(reporting.result(state, "contact").status, "acknowledged")

local failed = reporting.new()
assert(reporting.request(failed, "action", 10))
local failed_reservation = assert(reporting.reserve(failed, 11))
eq(failed_reservation.target.cluster, 0x0101)
eq(failed_reservation.target.attribute, 0x0055)
eq(failed_reservation.target.data_type, 0x21)
assert(reporting.mark_sent(failed, failed_reservation, 11))
assert(not reporting.response(failed, {
  endpoint=1, cluster=0x0101, command=7, direction="server_to_client",
  manufacturer=0x1234, global_status=0
}, 12))
local ok, failed_status = reporting.response(failed, {
  endpoint = 1, cluster = 0x0101, command = 0x07,
  direction = "server_to_client", manufacturer = 0x115F,
  records = { { direction = 0, attribute = 0x0055, status = 0x86 } }
}, 12)
eq(ok, false)
eq(failed_status, "failed")
eq(failed.response_status, 0x86)
local failed_repeat, failed_repeat_reason = reporting.request(failed, "action", 13)
eq(failed_repeat, nil)
eq(failed_repeat_reason, "H34 waiting for late response guard")
assert(reporting.request(failed, "contact", 11 + reporting.RESPONSE_TIMEOUT + reporting.LATE_GUARD))
eq(failed.results.action.status, "failed")
eq(failed.results.action.response_status, 0x86)

local timed = reporting.new()
assert(reporting.request(timed, "contact", 20))
local timed_token = assert(reporting.reserve(timed, 21))
assert(reporting.mark_sent(timed, timed_token, 21))
local expired, expire_reason = reporting.expire(
  timed, 21 + reporting.RESPONSE_TIMEOUT, timed_token)
eq(expired, true)
eq(expire_reason, "timeout")
eq(reporting.status(timed), "timeout")
eq(reporting.is_busy(timed), false)
local early_timed, early_timed_reason = reporting.request(timed, "contact", 32)
eq(early_timed, nil)
eq(early_timed_reason, "H34 waiting for late response guard")
assert(reporting.request(timed, "contact", 21 + reporting.RESPONSE_TIMEOUT + reporting.LATE_GUARD))
local timed_retry = assert(reporting.reserve(timed, 21 + reporting.RESPONSE_TIMEOUT + reporting.LATE_GUARD))
assert(timed_retry.attempt_id > timed_token.attempt_id)

local uncertain = reporting.new()
assert(reporting.request(uncertain, "action", 30))
local uncertain_token = assert(reporting.reserve(uncertain, 31))
assert(reporting.mark_uncertain(uncertain, uncertain_token, 31, "bind send uncertain"))
local uncertain_expired = reporting.expire(
  uncertain, 31 + reporting.RESPONSE_TIMEOUT, uncertain_token)
eq(uncertain_expired, true)
eq(uncertain.last_error, "response timeout after uncertain local send")
local early_uncertain, early_uncertain_reason = reporting.request(uncertain, "action", 42)
eq(early_uncertain, nil)
eq(early_uncertain_reason, "H34 waiting for late response guard")
assert(reporting.request(uncertain, "action", 31 + reporting.RESPONSE_TIMEOUT + reporting.LATE_GUARD))
assert(reporting.reserve(uncertain, 31 + reporting.RESPONSE_TIMEOUT + reporting.LATE_GUARD))

local restarted = reporting.new()
assert(reporting.request(restarted, "contact", 40))
eq(reporting.interrupt(restarted), true)
eq(reporting.status(restarted), "interrupted")
eq(reporting.is_busy(restarted), false)
assert(reporting.request(restarted, "contact", 41))
assert(reporting.reserve(restarted, 42))

local clock_rollback = reporting.new()
assert(reporting.request(clock_rollback, "contact", 50))
local rollback_token = assert(reporting.reserve(clock_rollback, 51))
assert(reporting.mark_sent(clock_rollback, rollback_token, 51))
local rolled, why = reporting.expire(clock_rollback, 49, rollback_token)
eq(rolled, true)
eq(why, "clock rollback")
eq(reporting.status(clock_rollback), "timeout")

local canceled = reporting.new()
assert(reporting.request(canceled, "action", 60))
assert(reporting.cancel_if_observed(canceled))
eq(reporting.status(canceled), "not_applicable")
eq(reporting.reserve(canceled, 61), nil)
assert(reporting.request(canceled, "contact", 61))

local late = reporting.new()
assert(reporting.request(late, "contact", 70))
local late_token = assert(reporting.reserve(late, 71))
assert(reporting.mark_sent(late, late_token, 71))
eq(reporting.response(late, {
  endpoint = 1, cluster = 0x0006, command = 0x07,
  direction = "server_to_client", manufacturer = false, global_status = 0
}, late_token.deadline), nil)
eq(late.status, "timeout")

print("Aqara P100 H34 reporting experiment tests passed")
