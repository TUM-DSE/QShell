#include "Vtb.h"
#include "verilated.h"
#include <algorithm>
#include <array>
#include <cstdint>
#include <cstdio>
#include <deque>
#include <iostream>
#include <memory>
#include <stdexcept>
#include <string>
#include <vector>

struct Beat {
  std::array<uint8_t, 64> data{};
  uint64_t keep = 0;
  bool last = false;
};
using Bytes = std::vector<uint8_t>;
static uint64_t le(const uint8_t *p, int n) {
  uint64_t x = 0;
  for (int i = 0; i < n; i++)
    x |= uint64_t(p[i]) << (8 * i);
  return x;
}
static void read_exact(uint8_t *p, size_t n) {
  if (fread(p, 1, n, stdin) != n)
    throw std::runtime_error("truncated bridge input");
}
static void put_ok() { fputc(0, stdout); }
static void write_beat(const Beat &b) {
  put_ok();
  fputc(b.last, stdout);
  for (int i = 0; i < 8; i++)
    fputc((b.keep >> (8 * i)) & 255, stdout);
  fwrite(b.data.data(), 1, 64, stdout);
}

class Pair {
  std::unique_ptr<VerilatedContext> ctx = std::make_unique<VerilatedContext>();
  std::unique_ptr<Vtb> dut = std::make_unique<Vtb>(ctx.get());
  uint64_t cycles[2] = {0, 0};
  uint64_t total[2] = {0, 0}, input_stalls[2] = {0, 0};
  int64_t workload_start[2] = {-1, -1}, workload_end[2] = {-1, -1};
  unsigned commands = 0;
  std::deque<Beat> responses;
  std::vector<Beat> pending;
  bool ready(int p) { return p ? dut->qr : dut->nr; }
  void drive(int p, const Beat *b) {
    auto &d = p ? dut->qd : dut->nd;
    for (int i = 0; i < 16; i++)
      d[i] = b ? uint32_t(le(b->data.data() + i * 4, 4)) : 0;
    if (p) {
      dut->qk = b ? b->keep : 0;
      dut->ql = b ? b->last : 0;
      dut->qv = b != nullptr;
    } else {
      dut->nk = b ? b->keep : 0;
      dut->nl = b ? b->last : 0;
      dut->nv = b != nullptr;
    }
    dut->eval();
  }
  struct Sample {
    bool accepted = false, output = false;
    Beat beat;
    uint64_t cycle;
  };
  Sample tick(int p) {
    dut->eval();
    Sample s;
    s.cycle = cycles[p]++;
    s.accepted = ready(p) && (p ? dut->qv : dut->nv);
    s.output = p ? dut->qov : dut->nov;
    if (s.output) {
      s.beat.keep = p ? dut->qok : dut->nok;
      s.beat.last = p ? dut->qol : dut->nol;
      auto &d = p ? dut->qod : dut->nod;
      for (int i = 0; i < 64; i++)
        s.beat.data[i] = (d[i / 4] >> (8 * (i % 4))) & 255;
    }
    if (p)
      dut->qclk = 1;
    else
      dut->nclk = 1;
    ctx->timeInc(2);
    dut->eval();
    if (p)
      dut->qclk = 0;
    else
      dut->nclk = 0;
    ctx->timeInc(2);
    dut->eval();
    return s;
  }
  std::vector<Beat> run(int p, const std::vector<Beat> &in, bool response,
                        unsigned opcode) {
    size_t sent = 0;
    int64_t start = -1, end = -1;
    std::vector<Beat> out;
    uint64_t offered = cycles[p];
    if (commands > 0 && int64_t(offered) != workload_end[p] + 1)
      throw std::runtime_error("artificial inter-command idle cycle");
    for (unsigned watchdog = 0; watchdog < 1000000; watchdog++) {
      drive(p, sent < in.size() ? &in[sent] : nullptr);
      // Observe readiness after the active edge; never insert a polling edge.
      // The next command can begin on the immediately following clock edge.
      // CPU/IPC time does not advance either independently clocked datapath.
      auto s = tick(p);
      if (s.accepted) {
        if (start < 0) {
          start = s.cycle;
          if (workload_start[p] < 0)
            workload_start[p] = start;
        }
        sent++;
      }
      if (s.output) {
        out.push_back(s.beat);
        if (s.beat.last) {
          if (!response)
            throw std::runtime_error("unexpected RTL error/response on write");
          end = s.cycle;
        }
      }
      if (!response && sent == in.size() && start >= 0 && ready(p))
        end = s.cycle;
      if (end >= 0) {
        drive(p, nullptr);
        if (sent != in.size() || end < start)
          throw std::runtime_error("incomplete transaction");
        workload_end[p] = end;
        total[p] += end - start;
        if (commands > 0)
          input_stalls[p] += start - offered;
        std::cerr << "TRANSACTION path=" << (p ? "qshell" : "native")
                  << " command=" << commands << " opcode=" << opcode
                  << " offer_cycle=" << offered << " start_cycle=" << start
                  << " end_cycle=" << end << " cycles=" << end - start << "\n";
        return out;
      }
    }
    throw std::runtime_error("RTL transaction timeout");
  }
  static Bytes flatten(const std::vector<Beat> &beats) {
    Bytes bytes;
    for (auto &b : beats)
      for (int i = 0; i < 64; i++)
        if ((b.keep >> i) & 1)
          bytes.push_back(b.data[i]);
    return bytes;
  }

public:
  Pair() {
    dut->nreset = 0;
    dut->qreset = 0;
    dut->nclk = 0;
    dut->qclk = 0;
    drive(0, nullptr);
    drive(1, nullptr);
    for (int i = 0; i < 16; i++) {
      tick(0);
      tick(1);
    }
    dut->nreset = 1;
    dut->qreset = 1;
    for (int i = 0; i < 32; i++) {
      tick(0);
      tick(1);
    }
  }
  void send(const Beat &b) {
    pending.push_back(b);
    if (pending.size() == 1) {
      if (b.keep != UINT64_MAX || b.last)
        throw std::runtime_error("invalid QSH2 first beat");
      return;
    }
    if (pending.size() != 2 || b.keep != ((uint64_t(1) << 48) - 1) || !b.last)
      throw std::runtime_error("invalid QSH2 continuation");
    auto wire = flatten(pending);
    if (wire.size() != 112 || le(wire.data(), 4) != 0x32485351 ||
        le(wire.data() + 12, 4) != 64)
      throw std::runtime_error("invalid QSH2 request");
    Beat native;
    native.keep = UINT64_MAX;
    native.last = true;
    std::copy(wire.begin() + 48, wire.end(), native.data.begin());
    if (le(native.data.data(), 4) != 0x3151424d)
      throw std::runtime_error("invalid MBQ1 request");
    unsigned op = native.data[5];
    if (op < 1 || op > 4)
      throw std::runtime_error("unexpected operation");
    bool response = op == 3 || op == 4;
    auto nr = run(0, {native}, response, op);
    auto qr = run(1, pending, response, op);
    auto nb = flatten(nr), qb = flatten(qr);
    if (response) {
      if (nr.size() != 1 || nr[0].keep != UINT64_MAX || !nr[0].last ||
          qr.size() != 2 || qr[0].keep != UINT64_MAX || qr[0].last ||
          qr[1].keep != ((uint64_t(1) << 48) - 1) || !qr[1].last)
        throw std::runtime_error("invalid complete response framing");
      if (nb.size() != 64 || qb.size() != 112 ||
          !std::equal(nb.begin(), nb.end(), qb.begin() + 48))
        throw std::runtime_error("complete native/QSH2 response mismatch");
      if (le(qb.data(), 4) != 0x32485351 || le(qb.data() + 12, 4) != 64)
        throw std::runtime_error("invalid RTL QSH2 response");
      for (auto &r : qr)
        responses.push_back(r);
    } else if (!nb.empty() || !qb.empty())
      throw std::runtime_error("unexpected write response");
    pending.clear();
    commands++;
    if (op == 4) {
      auto n = workload_end[0] - workload_start[0],
           q = workload_end[1] - workload_start[1];
      if (n != int64_t(total[0] + commands - 1 + input_stalls[0]) ||
          q != int64_t(total[1] + commands - 1 + input_stalls[1]))
        throw std::runtime_error("workload interval accounting mismatch");
      std::cerr << "MICRO_MATCHED_WORKLOAD_PASS commands=" << commands
                << " native_cycles=" << n << " qshell_cycles=" << q
                << " overhead_cycles=" << q - n
                << " native_transaction_cycles=" << total[0]
                << " qshell_transaction_cycles=" << total[1]
                << " clock_ns=4 responses_equal=1\n";
    }
  }
  Beat receive() {
    if (responses.empty())
      throw std::runtime_error("no RTL response available");
    Beat b = responses.front();
    responses.pop_front();
    return b;
  }
};
int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  try {
    Pair pair;
    int command;
    while ((command = fgetc(stdin)) != EOF) {
      if (command == 1) {
        uint8_t header[9];
        read_exact(header, 9);
        Beat b;
        b.last = header[0];
        b.keep = le(header + 1, 8);
        read_exact(b.data.data(), 64);
        pair.send(b);
        put_ok();
      } else if (command == 2) {
        write_beat(pair.receive());
      } else
        throw std::runtime_error("unknown bridge request");
      fflush(stdout);
    }
    return 0;
  } catch (const std::exception &e) {
    std::string msg = e.what();
    fputc(1, stdout);
    for (int i = 0; i < 4; i++)
      fputc((msg.size() >> (8 * i)) & 255, stdout);
    fwrite(msg.data(), 1, msg.size(), stdout);
    fflush(stdout);
    std::cerr << "MICRO_BRIDGE_FAIL " << msg << "\n";
    return 1;
  }
}
