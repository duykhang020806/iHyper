// SPDX-License-Identifier: GPL-3.0-or-later

// Read-only Dual-SIM cellular state mirrored from Android's SubscriptionManager,
// TelephonyManager, TelephonyCallback, and ConnectivityManager over the existing
// battery link (hostlink.h) as a 188-byte 'IDCL' record (4-byte magic + 184-byte Report).
//
// Privacy boundary: no sensitive identifiers (IMSI, ICCID, IMEI, MSISDN/phone number,
// cell ID, LAC/TAC) are collected, transmitted, or stored.
#pragma once
#include <cstdint>

namespace idroid::cellular {

inline constexpr uint32_t kMagic = 0x4c434449;  // 'IDCL'
inline constexpr uint32_t kVersion = 1;
inline constexpr uint32_t kMaxSims = 2;
inline constexpr uint32_t kMaxCarrierBytes = 64;

// Report::flags bits.
inline constexpr uint32_t kFlagPermissionGranted = 1u << 0;
inline constexpr uint32_t kFlagAirplaneMode = 1u << 1;
inline constexpr uint32_t kFlagMobileDataEnabled = 1u << 2;
inline constexpr uint32_t kFlagCellularActive = 1u << 3;
inline constexpr uint32_t kFlagWifiActive = 1u << 4;
inline constexpr uint32_t kKnownFlagsMask =
    kFlagPermissionGranted | kFlagAirplaneMode | kFlagMobileDataEnabled |
    kFlagCellularActive | kFlagWifiActive;

// SimSlot::sim_state values.
inline constexpr uint8_t kSimUnknown = 0;
inline constexpr uint8_t kSimAbsent = 1;
inline constexpr uint8_t kSimReady = 2;
inline constexpr uint8_t kSimLocked = 3;
inline constexpr uint8_t kSimError = 4;

// SimSlot::network_tech values.
inline constexpr uint8_t kTechNone = 0;
inline constexpr uint8_t kTech2G = 1;
inline constexpr uint8_t kTech3G = 2;
inline constexpr uint8_t kTech4G = 3;
inline constexpr uint8_t kTech5G = 4;

// SimSlot::service_state values.
inline constexpr uint8_t kServiceInService = 0;
inline constexpr uint8_t kServiceOutOfService = 1;
inline constexpr uint8_t kServiceEmergencyOnly = 2;
inline constexpr uint8_t kServicePowerOff = 3;

struct __attribute__((packed)) SimSlot {
  uint8_t present;        // 0 or 1
  uint8_t sim_state;      // kSim*
  uint8_t signal_level;   // 0..4 (Android SignalStrength.getLevel())
  uint8_t network_tech;   // kTech*
  uint8_t service_state;  // kService*
  uint8_t roaming;        // 0 or 1
  uint8_t is_data_sim;    // 0 or 1
  uint8_t reserved;       // 0
  int32_t dbm;            // -140..-30, or 0 if unavailable
  uint8_t carrier_len;    // 0..63
  uint8_t pad[3];         // 0
  char carrier[kMaxCarrierBytes];  // sanitized UTF-8 display name, zero-padded
};
static_assert(sizeof(SimSlot) == 80, "cellular SimSlot wire layout");

struct __attribute__((packed)) Report {
  uint32_t version;           // kVersion
  uint32_t flags;             // kFlag*
  uint32_t active_sim_count;  // 0..kMaxSims
  int32_t default_data_slot;  // -1 none, 0..1
  int32_t default_voice_slot; // -1 none, 0..1
  uint32_t reserved;          // 0
  SimSlot slots[kMaxSims];
};
static_assert(sizeof(Report) == 184, "cellular Report wire layout");

// Validates wire bounds before accepting a report from the host link.
bool valid_report(const Report& r);

// Shared state across guest processes: made once before the first fork.
void init();

// Stores a new validated report (the battery link's thread).
void report(const Report& r);

// Reads the latest report and its generation. False before the first report arrives.
bool current(Report* out, uint32_t* generation);

// Blocks until generation advances past `seen_generation` or `timeout_ms` elapses.
// Returns true if a report is available in `out`.
bool wait_for_change(uint32_t seen_generation, int32_t timeout_ms, Report* out, uint32_t* generation);

}  // namespace idroid::cellular
