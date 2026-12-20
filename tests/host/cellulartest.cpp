// SPDX-License-Identifier: GPL-3.0-or-later

#include <atomic>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <thread>

#include "../../kernel/cellular.h"
#include "../../kernel/shm.h"

namespace {

int failures = 0;

void check(bool ok, const char* msg) {
  if (!ok) {
    std::fprintf(stderr, "FAIL: %s\n", msg);
    ++failures;
  }
}

idroid::cellular::Report make_base() {
  idroid::cellular::Report r{};
  r.version = idroid::cellular::kVersion;
  r.flags = idroid::cellular::kFlagPermissionGranted | idroid::cellular::kFlagWifiActive;
  r.active_sim_count = 0;
  r.default_data_slot = -1;
  r.default_voice_slot = -1;
  return r;
}

}  // namespace

int main() {
  using namespace idroid::cellular;
  static_assert(sizeof(SimSlot) == 80, "SimSlot must be 80 bytes");
  static_assert(sizeof(Report) == 184, "Report must be 184 bytes");

  // 0 SIM valid baseline.
  Report zero = make_base();
  check(valid_report(zero), "0-SIM report is valid");

  // 1 SIM valid.
  Report single = make_base();
  single.active_sim_count = 1;
  single.default_data_slot = 0;
  single.default_voice_slot = 0;
  single.slots[0].present = 1;
  single.slots[0].sim_state = kSimReady;
  single.slots[0].signal_level = 4;
  single.slots[0].network_tech = kTech5G;
  single.slots[0].service_state = kServiceInService;
  single.slots[0].is_data_sim = 1;
  single.slots[0].dbm = -82;
  const char* c1 = "Viettel";
  single.slots[0].carrier_len = static_cast<uint8_t>(std::strlen(c1));
  std::memcpy(single.slots[0].carrier, c1, single.slots[0].carrier_len);
  check(valid_report(single), "1-SIM 5G report is valid");

  // 2 SIM valid (Dual-SIM with independent signal and tech).
  Report dual = single;
  dual.active_sim_count = 2;
  dual.slots[1].present = 1;
  dual.slots[1].sim_state = kSimReady;
  dual.slots[1].signal_level = 2;
  dual.slots[1].network_tech = kTech4G;
  dual.slots[1].service_state = kServiceInService;
  dual.slots[1].roaming = 1;
  dual.slots[1].is_data_sim = 0;
  dual.slots[1].dbm = -104;
  const char* c2 = "MobiFone";
  dual.slots[1].carrier_len = static_cast<uint8_t>(std::strlen(c2));
  std::memcpy(dual.slots[1].carrier, c2, dual.slots[1].carrier_len);
  check(valid_report(dual), "2-SIM independent 5G+4G report is valid");

  // Reject malformed reports.
  Report bad = dual;
  bad.version = 99;
  check(!valid_report(bad), "wrong version rejected");

  bad = dual;
  bad.flags |= (1u << 31);
  check(!valid_report(bad), "unknown flag bit rejected");

  bad = dual;
  bad.active_sim_count = 3;
  check(!valid_report(bad), "active_sim_count > 2 rejected");

  bad = dual;
  bad.default_data_slot = 2;
  check(!valid_report(bad), "default_data_slot out of range rejected");

  bad = dual;
  bad.slots[0].signal_level = 5;
  check(!valid_report(bad), "signal_level > 4 rejected");

  bad = dual;
  bad.slots[0].network_tech = 5;
  check(!valid_report(bad), "network_tech > 5G rejected");

  bad = dual;
  bad.slots[0].dbm = -20;
  check(!valid_report(bad), "dbm out of range rejected");

  bad = dual;
  bad.slots[0].carrier_len = kMaxCarrierBytes;
  check(!valid_report(bad), "carrier_len >= 64 rejected");

  // Exercise report(), current(), and wait_for_change() including a concurrent
  // publication racing with the blocking wait.
  idroid::shm::init();
  init();
  Report out{};
  uint32_t gen = 0;
  check(!current(&out, &gen), "current() false before first report");
  check(!wait_for_change(0, 20, &out, &gen), "wait_for_change() times out before first report");

  report(single);
  check(current(&out, &gen) && gen == 1 && out.active_sim_count == 1,
        "first report stored with gen=1");
  check(wait_for_change(0, 0, &out, &gen) && gen == 1,
        "wait_for_change(0, 0) returns existing gen=1 immediately");
  check(!wait_for_change(1, 20, &out, &gen),
        "wait_for_change(1, 20) times out with no new report");

  // Concurrent publish during blocking wait must wake immediately and return gen=2.
  std::atomic<bool> waiter_done{false};
  std::thread pub([&]() {
    std::this_thread::sleep_for(std::chrono::milliseconds(30));
    report(dual);
  });
  const auto t0 = std::chrono::steady_clock::now();
  const bool woke = wait_for_change(1, 2000, &out, &gen);
  const auto elapsed_ms = std::chrono::duration_cast<std::chrono::milliseconds>(
                              std::chrono::steady_clock::now() - t0)
                              .count();
  waiter_done.store(true);
  pub.join();
  check(woke && gen == 2 && out.active_sim_count == 2,
        "wait_for_change() woke with concurrent gen=2 dual report");
  check(elapsed_ms < 1000, "wait_for_change() did not miss wakeup or hit full timeout");

  if (failures) {
    std::fprintf(stderr, "cellulartest: %d failure(s)\n", failures);
    return 1;
  }
  std::puts("cellulartest: all ok");
  return 0;
}
