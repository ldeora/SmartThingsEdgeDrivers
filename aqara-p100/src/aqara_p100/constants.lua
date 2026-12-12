local M = {
  MANUFACTURER_CODE = 0x115F,
  ENDPOINT = 1,
  PROFILE_ID = 0x0104,
  MODEL = "lumi.vibration.agl002",
  MANUFACTURER = "Aqara",
  CAPTURE_CLUSTERS = {
    0x0000, -- Basic (including FFF0 reset-prevention requests)
    0x0006, -- On/Off (contact)
    0x000C, -- Analog Input (both advertised endpoints; endpoint 2 remains diagnostic)
    0x0101, -- Door Lock (P100 action attribute 0055)
    0xFCC0  -- Lumi (telemetry, settings, posture and advanced observations)
  },
  GLOBAL_COMMANDS = {
    0x0A, -- Report Attributes
    0x01, -- Read Attributes Response
    0x04, -- Write Attributes Response
    0x0B  -- Default Response
  },
  COMMAND = {
    READ_ATTRIBUTES_RESPONSE = 0x01,
    WRITE_ATTRIBUTES_RESPONSE = 0x04,
    REPORT_ATTRIBUTES = 0x0A,
    DEFAULT_RESPONSE = 0x0B
  },
  FIELD = {
    RUNTIME = "aqara_p100_runtime_v1",
    PERSISTED = "aqara_p100_persisted_v1"
  },
  BASIC_ATTRIBUTE = {
    APPLICATION_VERSION = 0x0001,
    STACK_VERSION = 0x0002,
    HARDWARE_VERSION = 0x0003,
    MANUFACTURER_NAME = 0x0004,
    MODEL_IDENTIFIER = 0x0005,
    DATE_CODE = 0x0006,
    SOFTWARE_BUILD_ID = 0x4000
  }
}
return M
