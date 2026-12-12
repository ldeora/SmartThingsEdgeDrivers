-- WP1a wire examples. No SmartThings hardware capture is claimed.
-- ZCL frames begin at frame control, not APS/NWK/MAC headers.
return {
  {
    id = "published-p100-00f7", kind = "tlv", evidence = "external",
    endpoint = 1, cluster = 0xFCC0,
    source = "https://github.com/Koenkk/zigbee2mqtt/issues/31503",
    source_location = "Original issue body, Database entry, endpoint 1 manuSpecificLumi attribute 247",
    retrieved_on = "2026-12-12", attribute = 0x00F7,
    -- Attribute value only; outer ZCL metadata not available.
    hex = "05 21 09 00 0A 21 F8 F9 0C 20 0A 0D 23 15 00 00 00 13 20 00 17 21 06 0B 18 20 64 1A 21 30 0B 1C 10 00 65 20 05", length = 37,
  },
  {
    id = "synthetic-contact-report", kind = "zcl", evidence = "synthetic",
    endpoint = 1, cluster = 0x06,
    command = 0x0A, sequence = 0x10, manufacturer = false, direction = "server_to_client",
    hex = "18 10 0A 00 00 10 01", length = 7,
  },
  {
    id = "synthetic-action-report", kind = "zcl", evidence = "synthetic",
    endpoint = 1, cluster = 0x101,
    command = 0x0A, sequence = 0x11, manufacturer = false, direction = "server_to_client",
    hex = "18 11 0A 55 00 21 02 00", length = 8,
  },
  {
    id = "synthetic-sticky-action-read", kind = "zcl", evidence = "synthetic",
    endpoint = 1, cluster = 0x101,
    command = 0x01, sequence = 0x12, manufacturer = false, direction = "server_to_client",
    hex = "18 12 01 55 00 00 21 02 00", length = 9,
  },
  {
    id = "synthetic-static-report", kind = "zcl", evidence = "synthetic",
    endpoint = 1, cluster = 0xFCC0,
    command = 0x0A, sequence = 0x13, manufacturer = 0x115F, direction = "server_to_client",
    hex = "1C 5F 11 13 0A F3 01 10 01", length = 9,
  },
  {
    id = "synthetic-reset-prefix", kind = "zcl", evidence = "synthetic",
    endpoint = 1, cluster = 0x00,
    command = 0x0A, sequence = 0x14, manufacturer = 0x115F, direction = "server_to_client",
    hex = "1C 5F 11 14 0A F0 FF 41 09 AA 10 05 41 87 01 01 10 00", length = 18,
  },
  {
    id = "synthetic-reset-prefix-no-manufacturer", kind = "zcl", evidence = "synthetic",
    endpoint = 1, cluster = 0x00,
    command = 0x0A, sequence = 0x15, manufacturer = false, direction = "server_to_client",
    hex = "18 15 0A F0 FF 41 09 AA 10 05 41 87 01 01 10 00", length = 16,
  },
  {
    id = "synthetic-prevent-leave-report", kind = "zcl", evidence = "synthetic",
    endpoint = 1, cluster = 0xFCC0,
    command = 0x0A, sequence = 0x16, manufacturer = 0x115F, direction = "server_to_client",
    hex = "1C 5F 11 16 0A FC 00 10 00", length = 9,
  },
  {
    id = "synthetic-mode-write", kind = "zcl", evidence = "synthetic",
    endpoint = 1, cluster = 0xFCC0,
    command = 0x02, sequence = 0x22, manufacturer = 0x115F, direction = "client_to_server",
    hex = "04 5F 11 22 02 16 01 20 05", length = 9,
  },
  {
    id = "synthetic-write-success", kind = "zcl", evidence = "synthetic",
    endpoint = 1, cluster = 0xFCC0,
    command = 0x04, sequence = 0x22, manufacturer = 0x115F, direction = "server_to_client",
    hex = "1C 5F 11 22 04 00", length = 6,
  },
  {
    id = "synthetic-write-unsupported", kind = "zcl", evidence = "synthetic",
    endpoint = 1, cluster = 0xFCC0,
    command = 0x04, sequence = 0x22, manufacturer = 0x115F, direction = "server_to_client",
    hex = "1C 5F 11 22 04 86 16 01", length = 8,
  },
  {
    -- A successful Default Response is unexpected for an ordinary Write Attributes.
    id = "synthetic-default-response-unexpected-success", kind = "zcl", evidence = "synthetic",
    endpoint = 1, cluster = 0xFCC0,
    command = 0x0B, sequence = 0x22, manufacturer = 0x115F, direction = "server_to_client",
    hex = "1C 5F 11 22 0B 02 00", length = 7,
  },
  {
    -- Example error response: MALFORMED_COMMAND (0x80), not a device capture.
    id = "synthetic-default-response-error", kind = "zcl", evidence = "synthetic",
    endpoint = 1, cluster = 0xFCC0,
    command = 0x0B, sequence = 0x22, manufacturer = 0x115F, direction = "server_to_client",
    hex = "1C 5F 11 22 0B 02 80", length = 7,
  },
  {
    id = "synthetic-analog-input-report", kind = "zcl", evidence = "synthetic",
    endpoint = 2, cluster = 0x0C,
    command = 0x0A, sequence = 0x23, manufacturer = false, direction = "server_to_client",
    hex = "18 23 0A 55 00 39 00 00 00 00", length = 10,
  },
}
