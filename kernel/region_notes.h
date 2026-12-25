// SPDX-License-Identifier: GPL-3.0-or-later

// The private anonymous memory ikernel made lately for a message's out-of-line data or a guest's
// read-write anonymous mmap, by address: what mach_vm_region answers of it without reading
// /proc/self/maps. Core Animation's render server asks for the region of every piece of picture
// data in each transaction it takes, many of them in the same few blocks, and the GPU bundle asks
// for the pages it just mapped for a no-copy buffer; the process has some thousand mappings, whose
// text before the one asked for the host writes out each time (the app's SELinux domain refuses
// PROCMAP_QUERY).
//
// A note says "all of [lo, hi) is private anonymous memory as it was made, readable and writable".
// Whatever changes that memory, its protection or its mapping drops the notes it meets first
// (memobj.cpp), so a note that is there is true; where none covers an address, the host's map
// answers.
#pragma once
#include <atomic>
#include <cstdint>

namespace idroid::memobj {

class RegionNotes {
 public:
  void add(uint64_t lo, uint64_t hi) {
    if (hi <= lo) return;
    AddingScope adding(adding_);
    Guard g(lock_);
    uint64_t mask = drop_locked(lo, hi);
    notes_[next_] = {lo, hi};
    mask |= 1ull << next_;
    next_ = (next_ + 1) & (kNotes - 1);
    active_.store(mask, std::memory_order_release);
  }
  // The memory of [lo, hi) goes, or becomes something else.
  void forget(uint64_t lo, uint64_t hi) {
    if (hi <= lo) return;
    // Check adding_ before active_: add() publishes active_ (release) before
    // decrementing adding_ (release), so observing adding_ == 0 guarantees any
    // completed add() is visible in active_.
    if (adding_.load(std::memory_order_acquire) == 0 &&
        active_.load(std::memory_order_acquire) == 0)
      return;
    Guard g(lock_);
    uint64_t mask = drop_locked(lo, hi);
    active_.store(mask, std::memory_order_release);
  }
  bool find(uint64_t at, uint64_t* lo, uint64_t* hi) {
    if (active_.load(std::memory_order_acquire) == 0) return false;
    Guard g(lock_);
    for (uint64_t m = active_.load(std::memory_order_relaxed); m; m &= m - 1) {
      const Note& n = notes_[__builtin_ctzll(m)];
      if (at >= n.lo && at < n.hi) {
        *lo = n.lo, *hi = n.hi;
        return true;
      }
    }
    return false;
  }
  // [*lo, *hi) holds `at`, which no note covers: without the notes on either side of it.
  void clip(uint64_t at, uint64_t* lo, uint64_t* hi) {
    if (active_.load(std::memory_order_acquire) == 0) return;
    Guard g(lock_);
    for (uint64_t m = active_.load(std::memory_order_relaxed); m; m &= m - 1) {
      const Note& n = notes_[__builtin_ctzll(m)];
      if (n.hi <= at && n.hi > *lo) *lo = n.hi;
      if (n.lo > at && n.lo < *hi) *hi = n.lo;
    }
  }
  // A new program, or a forked child: the lock may be another thread's, which is not here.
  void reset(bool keep) {
    lock_.clear(std::memory_order_relaxed);
    adding_.store(0, std::memory_order_relaxed);
    if (keep) return;
    for (uint64_t m = active_.load(std::memory_order_relaxed); m; m &= m - 1)
      notes_[__builtin_ctzll(m)] = {};
    next_ = 0;
    active_.store(0, std::memory_order_relaxed);
  }

 private:
  struct Note {
    uint64_t lo, hi;
  };
  struct AddingScope {
    explicit AddingScope(std::atomic<uint32_t>& c) : c_(c) {
      c_.fetch_add(1, std::memory_order_acq_rel);
    }
    ~AddingScope() { c_.fetch_sub(1, std::memory_order_release); }
    std::atomic<uint32_t>& c_;
  };
  struct Guard {
    explicit Guard(std::atomic_flag& l) : l_(l) { while (l_.test_and_set(std::memory_order_acquire)) {} }
    ~Guard() { l_.clear(std::memory_order_release); }
    std::atomic_flag& l_;
  };
  uint64_t drop_locked(uint64_t lo, uint64_t hi) {
    uint64_t mask = active_.load(std::memory_order_relaxed);
    for (uint64_t m = mask; m; m &= m - 1) {
      const int i = __builtin_ctzll(m);
      if (notes_[i].lo < hi && notes_[i].hi > lo) {
        notes_[i] = {};
        mask &= ~(1ull << i);
      }
    }
    return mask;
  }
  static constexpr int kNotes = 64;
  static_assert(kNotes == 64);
  Note notes_[kNotes] = {};
  int next_ = 0;
  std::atomic<uint64_t> active_{0};
  std::atomic<uint32_t> adding_{0};
  std::atomic_flag lock_ = ATOMIC_FLAG_INIT;
};

}  // namespace idroid::memobj
