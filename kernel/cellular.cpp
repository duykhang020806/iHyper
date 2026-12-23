// SPDX-License-Identifier: GPL-3.0-or-later

#include "cellular.h"

#include <atomic>
#include <cstring>
#include <ctime>
#include <new>

#include "log.h"
#include "shm.h"

namespace idroid::cellular {
namespace {

int64_t boottime_ns() {
  timespec ts{};
  clock_gettime(CLOCK_BOOTTIME, &ts);
  return int64_t{ts.tv_sec} * 1000000000LL + ts.tv_nsec;
}

struct Shared {
  shm::Lock lock;
  std::atomic<uint32_t> generation{0};
  std::atomic<uint32_t> wake{0};
  Report state{};
};
Shared* g_shared = nullptr;

bool valid_slot(const SimSlot& s) {
  if (s.present > 1 || s.sim_state > kSimError || s.signal_level > 4 ||
      s.network_tech > kTech5G || s.service_state > kServicePowerOff ||
      s.roaming > 1 || s.is_data_sim > 1 || s.carrier_len >= kMaxCarrierBytes) {
    return false;
  }
  if (s.dbm != 0 && (s.dbm < -140 || s.dbm > -30)) return false;
  return true;
}

}  // namespace

bool valid_report(const Report& r) {
  if (r.version != kVersion) return false;
  if ((r.flags & ~kKnownFlagsMask) != 0) return false;
  if (r.active_sim_count > kMaxSims) return false;
  if (r.default_data_slot < -1 || r.default_data_slot >= static_cast<int32_t>(kMaxSims))
    return false;
  if (r.default_voice_slot < -1 || r.default_voice_slot >= static_cast<int32_t>(kMaxSims))
    return false;
  for (uint32_t i = 0; i < kMaxSims; ++i) {
    if (!valid_slot(r.slots[i])) return false;
  }
  return true;
}

void init() { g_shared = new (shm::alloc(sizeof(Shared))) Shared(); }

void report(const Report& r) {
  if (!g_shared || !valid_report(r)) return;
  Report clean = r;
  for (uint32_t i = 0; i < kMaxSims; ++i) {
    // Guarantee NUL-termination and clear trailing bytes past carrier_len.
    const size_t n = clean.slots[i].carrier_len;
    if (n < kMaxCarrierBytes) {
      std::memset(clean.slots[i].carrier + n, 0, kMaxCarrierBytes - n);
    }
  }
  bool first;
  {
    shm::Hold hold(g_shared->lock);
    first = g_shared->generation.load(std::memory_order_relaxed) == 0;
    if (!first && std::memcmp(&g_shared->state, &clean, sizeof clean) == 0) return;
    g_shared->state = clean;
    g_shared->generation.fetch_add(1, std::memory_order_release);
  }
  shm::wake_all(&g_shared->wake);
  if (first) {
    logf("ikernel: cellular: first report (%u active SIM(s), flags=%#x)",
         clean.active_sim_count, clean.flags);
  }
}

bool current(Report* out, uint32_t* generation) {
  if (!g_shared || !out) return false;
  shm::Hold hold(g_shared->lock);
  const uint32_t gen = g_shared->generation.load(std::memory_order_acquire);
  if (gen == 0) return false;
  *out = g_shared->state;
  if (generation) *generation = gen;
  return true;
}

bool wait_for_change(uint32_t seen_generation, int32_t timeout_ms, Report* out,
                     uint32_t* generation) {
  if (!g_shared || !out) return false;
  if (timeout_ms < 0) timeout_ms = 0;
  if (timeout_ms > 60000) timeout_ms = 60000;
  if (timeout_ms > 0) {
    const int64_t deadline = boottime_ns() + int64_t{timeout_ms} * 1000000LL;
    for (;;) {
      // Sample wake sequence BEFORE checking generation so a concurrent report()
      // cannot slip between the check and shm::wait().
      const uint32_t seq = g_shared->wake.load(std::memory_order_acquire);
      const uint32_t gen = g_shared->generation.load(std::memory_order_acquire);
      if (gen != 0 && gen != seen_generation) break;
      const int64_t left = deadline - boottime_ns();
      if (left <= 0) break;
      bool interrupted = false;
      if (!shm::wait(&g_shared->wake, seq, left, &interrupted) || interrupted) break;
    }
  }
  shm::Hold hold(g_shared->lock);
  const uint32_t gen = g_shared->generation.load(std::memory_order_relaxed);
  if (gen == 0 || gen == seen_generation) return false;
  *out = g_shared->state;
  if (generation) *generation = gen;
  return true;
}

}  // namespace idroid::cellular
