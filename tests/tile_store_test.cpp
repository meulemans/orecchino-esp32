// Exercise the shared firmware's USB and BLE tile write protocol.
// SPDX-License-Identifier: GPL-3.0-or-later
#include "tile_store.h"

MockTileFS LittleFS;
bool rx_get_home(double*, double*) { return false; }

// The same unchanged bytes are used by each transfer and failure case.
static constexpr uint8_t test_data[] = {1, 2, 3};
static constexpr uint32_t test_crc = 0x55bc801d;
int mbedtls_base64_decode(unsigned char* out, size_t room, size_t* count,
                          const unsigned char* text, size_t length) {
  if (length != 4 || memcmp(text, "AQID", 4) || room < sizeof(test_data)) return -1;
  memcpy(out, test_data, sizeof(test_data));
  *count = sizeof(test_data);
  return 0;
}

uint32_t esp_rom_crc32_le(uint32_t crc, const uint8_t* data, uint32_t count) {
  crc = ~crc;
  for (uint32_t i = 0; i < count; i++) {
    crc ^= data[i];
    for (int bit = 0; bit < 8; bit++)
      crc = (crc >> 1) ^ ((crc & 1) ? 0xedb88320u : 0);
  }
  return ~crc;
}

static int failures = 0;
static void check(bool passed, const char* name) {
  printf("%s %s\n", passed ? "ok  " : "FAIL", name);
  if (!passed) failures++;
}

static constexpr char tile[] = "/tiles/12/123/456.jpg";
static constexpr char other_tile[] = "/tiles/12/123/457.jpg";
static const std::string full_tile((const char*)test_data, sizeof(test_data));
static std::string ble_reply;
static void capture_ble(const uint8_t* line, size_t count, HostLineKind) {
  ble_reply.append(reinterpret_cast<const char*>(line), count);
}

static std::string command(const char* cmd, const std::string& body = "", HostSrc source = SRC_SERIAL) {
  Serial.out.clear();
  ble_reply.clear();
  std::string line = std::string("{\"cmd\":\"") + cmd + "\"" + body + "}";
  tile_store_host_line(cmd, line.data(), ++g_millis, source);
  return source == SRC_SERIAL ? Serial.out : ble_reply;
}

static bool contains(const std::string& reply, const char* word) {
  return reply.find(word) != std::string::npos;
}

static bool begin(unsigned count = 3, HostSrc source = SRC_SERIAL) {
  return contains(command("fs_begin", std::string(",\"p\":\"") + tile + "\",\"size\":" +
                          std::to_string(count), source), "\"type\":\"ack\"");
}

static std::string chunk(HostSrc source = SRC_SERIAL) {
  return command("fs_data", ",\"q\":1,\"b64\":\"AQID\"", source);
}

static std::string end(uint32_t crc = test_crc, HostSrc source = SRC_SERIAL) {
  return command("fs_end", ",\"crc\":" + std::to_string(crc), source);
}

int main() {
  tile_store_begin(nullptr);
  host_link_add_sink(capture_ble, nullptr);
  ts_mkdirs(tile);
  LittleFS.files[tile] = "old";
  check(esp_rom_crc32_le(0, test_data, sizeof(test_data)) == test_crc, "fixture CRC is IEEE CRC32");

  check(begin() && contains(chunk(), "\"q\":1"), "USB stages a chunk and acknowledges it");
  check(LittleFS.files[tile] == "old" && LittleFS.files[TILE_UPLOAD_TMP] == full_tile,
        "an in-progress upload preserves the installed tile");
  const auto listing = command("fs_ls");
  check(!contains(listing, TILE_UPLOAD_TMP) && contains(listing, tile), "fs_ls cannot see the staging file");
  check(contains(end(), "\"type\":\"fs_ok\"") && LittleFS.files[tile] == full_tile &&
        !LittleFS.exists(TILE_UPLOAD_TMP) && tile_store_files_done() == 1,
        "successful commit replaces the tile once and counts it");

  LittleFS.files[tile] = "old";
  check(begin(6) && contains(chunk(), "\"q\":1") && contains(end(), "\"msg\":\"incomplete\"") &&
        LittleFS.files[tile] == "old" && !LittleFS.exists(TILE_UPLOAD_TMP),
        "a CRC covering only the received prefix does not commit it");
  check(begin() && contains(chunk(), "\"q\":1") && contains(end(0), "\"msg\":\"crc\"") &&
        LittleFS.files[tile] == "old" && !LittleFS.exists(TILE_UPLOAD_TMP),
        "a failed CRC leaves the existing tile in place");
  LittleFS.fail_rename = true;
  check(begin() && contains(chunk(), "\"q\":1") && contains(end(), "\"msg\":\"rename\"") &&
        LittleFS.files[tile] == "old" && !LittleFS.exists(TILE_UPLOAD_TMP),
        "a failed rename keeps the installed tile");
  LittleFS.fail_rename = false;
  LittleFS.short_write = true;
  check(begin() && contains(chunk(), "\"msg\":\"write\"") &&
        LittleFS.files[tile] == "old" && !LittleFS.exists(TILE_UPLOAD_TMP),
        "a short write discards only the staging file");
  LittleFS.short_write = false;
  check(begin() && contains(chunk(), "\"q\":1"), "all bytes were acknowledged before closing");
  LittleFS.files[TILE_UPLOAD_TMP].resize(2);
  check(contains(end(), "\"msg\":\"write\"") && LittleFS.files[tile] == "old" && !LittleFS.exists(TILE_UPLOAD_TMP),
        "a short file on storage does not replace the original");

  check(begin() && contains(chunk(SRC_BLE_BONDED), "\"msg\":\"busy\"") &&
        !begin(3, SRC_BLE_BONDED) && contains(end(test_crc, SRC_BLE_BONDED), "\"msg\":\"busy\"") &&
        contains(command("fs_rm", std::string(",\"p\":\"") + tile + "\"", SRC_BLE_BONDED), "\"msg\":\"busy\"") &&
        contains(chunk(), "\"q\":1"), "BLE cannot take over an in-progress USB transfer");
  g_millis += TILE_UPLOAD_IDLE_MS;
  tile_store_tick(g_millis);
  check(LittleFS.files[tile] == "old" && !LittleFS.exists(TILE_UPLOAD_TMP) &&
        contains(end(), "\"msg\":\"no file\""), "an inactive sender releases staging without losing the tile");
  check(begin(3, SRC_BLE_BONDED) && contains(chunk(SRC_BLE_BONDED), "\"q\":1") &&
        contains(end(test_crc, SRC_BLE_BONDED), "\"type\":\"fs_ok\""),
        "BLE can install a complete replacement after staging is free");

  LittleFS.files[tile] = "old";
  LittleFS.files[TILE_UPLOAD_TMP] = "orphan";
  tile_store_begin(nullptr);
  check(!LittleFS.exists(TILE_UPLOAD_TMP) && LittleFS.files[tile] == "old",
        "mount clears an orphan from an interrupted upload");
  LittleFS.capacity = TILE_FS_MARGIN + 3;
  check(!begin() && LittleFS.files.count(tile) && LittleFS.files[tile] == "old",
        "a full filesystem does not evict the tile being replaced");
  LittleFS.files[other_tile] = std::string(500, '\0');
  LittleFS.capacity = TILE_FS_MARGIN + 6;
  check(begin() && LittleFS.files.count(other_tile) == 0 && LittleFS.files[tile] == "old",
        "other tiles are still available for the existing eviction policy");
  ts_discard_upload();
  check(tile_store_files_done() == 2, "failed or canceled transfers never count as installed");
  return failures != 0;
}
