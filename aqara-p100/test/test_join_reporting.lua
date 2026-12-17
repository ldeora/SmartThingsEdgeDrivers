package.path = "src/?.lua;" .. package.path

local join = require "aqara_p100.join_reporting"

local state = join.new()
assert(join.begin(state, 10))
assert(state.started_at == 10)
assert(not join.begin(state, 11))

local contact_bind = assert(join.reserve(state, "contact", "bind", 11, 0x21))
assert(contact_bind.status == "reserved" and contact_bind.sequence == 0x21)
assert(not join.reserve(state, "contact", "bind", 12, 0x22))
assert(join.mark(state, "contact", "bind", "sent", 11))
assert(join.reserve(state, "contact", "configure", 12))
assert(join.mark(state, "contact", "configure", "sent", 12))

local matched, target, result = join.match_bind(state, 0x21, 0, 13)
assert(matched and target == "contact" and result == "acknowledged")
assert(join.operation(state, "contact", "bind").response_status == 0)
local duplicate_bind, _, duplicate_bind_reason = join.match_bind(state, 0x21, 0, 14)
assert(not duplicate_bind)
assert(duplicate_bind_reason == "duplicate pairing Bind response")

local configure_match, configure_target, status, configure_result =
  join.match_reporting_response(state, {
    endpoint = 1, cluster = 0x0006, command = 0x07,
    direction = "server_to_client", manufacturer = false,
    global_status = 0
  }, 14)
assert(configure_match and configure_target == "contact")
assert(status == 0 and configure_result == "acknowledged")
local duplicate_configure, _, _, duplicate_configure_reason =
  join.match_reporting_response(state, {
    endpoint = 1, cluster = 0x0006, command = 0x07,
    direction = "server_to_client", manufacturer = false,
    global_status = 0
  }, 15)
assert(not duplicate_configure)
assert(duplicate_configure_reason == "duplicate pairing Configure Reporting response")

assert(join.reserve(state, "action", "bind", 15, 0x22))
assert(join.mark(state, "action", "bind", "send_uncertain", 15, "local send failed"))
assert(join.reserve(state, "action", "configure", 16))
assert(join.mark(state, "action", "configure", "sent", 16))
-- Manufacturer-specific Action replies accepted, foreign codes and flagged
-- Contact replies remain rejected even with otherwise valid metadata.
assert(not join.match_reporting_response(state, {
  endpoint=1, cluster=0x0101, command=7, direction="server_to_client",
  manufacturer=0x1234, global_status=0
}, 17))
assert(not join.match_reporting_response(state, {
  endpoint=1, cluster=0x0006, command=7, direction="server_to_client",
  manufacturer=0x115F, global_status=0
}, 17))
local failed, failed_target, failed_status, failed_result =
  join.match_reporting_response(state, {
    endpoint = 1, cluster = 0x0101, command = 0x07,
    direction = "server_to_client", manufacturer = 0x115F,
    records = { { direction = 0, attribute = 0x0055, status = 0x86 } }
  }, 17)
assert(failed and failed_target == "action")
assert(failed_status == 0x86 and failed_result == "failed")

local ambiguous = join.new()
assert(join.begin(ambiguous, 20))
assert(join.reserve(ambiguous, "contact", "bind", 21, 0x33))
assert(join.mark(ambiguous, "contact", "bind", "sent", 21))
assert(join.reserve(ambiguous, "action", "bind", 22, 0x33))
assert(join.mark(ambiguous, "action", "bind", "sent", 22))
local ambiguous_match, _, ambiguous_reason =
  join.match_bind(ambiguous, 0x33, 0, 23)
assert(not ambiguous_match and ambiguous_reason == "ambiguous Bind sequence")

local expired = join.new()
assert(join.begin(expired, 30))
assert(join.reserve(expired, "contact", "configure", 31))
assert(join.mark(expired, "contact", "configure", "sent", 31))
local late = join.match_reporting_response(expired, {
  endpoint = 1, cluster = 0x0006, command = 0x07,
  direction = "server_to_client", manufacturer = false, global_status = 0
}, 31 + join.RESPONSE_WINDOW + 1)
assert(not late)

local interrupted = join.new()
assert(join.begin(interrupted, 40))
assert(join.reserve(interrupted, "action", "bind", 41, 0x44))
assert(join.interrupt(interrupted))
assert(join.operation(interrupted, "action", "bind").status == "send_uncertain")
assert(join.operation(interrupted, "action", "bind").sequence == 0x44)

local restored = join.new(join.snapshot(state))
assert(restored.targets.contact.bind.response_status == 0)
assert(restored.targets.action.configure.response_status == 0x86)

-- A completed cycle can be renewed only after all four attempts and their
-- bounded response windows have settled. The two target Bind sequences differ.
local cycle_state = join.new()
assert(join.begin(cycle_state, 100))
local cycle_sequences = {
  contact = join.bind_sequence(cycle_state, "contact"),
  action = join.bind_sequence(cycle_state, "action")
}
assert(cycle_sequences.contact ~= cycle_sequences.action)
for _, target in ipairs({ "contact", "action" }) do
  local base = target == "contact" and 100 or 102
  for _, operation in ipairs({ "bind", "configure" }) do
    local attempted_at = base + (operation == "configure" and 1 or 0)
    assert(join.reserve(cycle_state, target, operation, attempted_at,
      operation == "bind" and cycle_sequences[target] or nil))
    assert(join.mark(cycle_state, target, operation, "sent", attempted_at))
  end
end
local settled_at = 103 + join.RESPONSE_WINDOW
assert(not join.settled(cycle_state, settled_at - 1))
assert(not join.begin(cycle_state, settled_at - 1))
local previous_cycle = cycle_state.cycle
assert(join.settled(cycle_state, settled_at))
assert(join.begin(cycle_state, settled_at))
assert(cycle_state.cycle == previous_cycle + 1)
assert(next(cycle_state.targets) == nil)
assert(join.bind_sequence(cycle_state, "contact")
  ~= join.bind_sequence(cycle_state, "action"))
assert(not join.settled(cycle_state, settled_at))

print("Aqara P100 commissioning-cycle reporting tests passed")
