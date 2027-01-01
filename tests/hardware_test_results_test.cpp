#include "qshell/hardware_test_results.hpp"

#include <nlohmann/json.hpp>

#include <cassert>
#include <cmath>
#include <filesystem>
#include <fstream>
#include <string>

namespace {

namespace fs = std::filesystem;
using json = nlohmann::json;

void write(const fs::path &path, const std::string &text) {
  fs::create_directories(path.parent_path());
  std::ofstream(path) << text;
}

std::string manifest_row(unsigned endpoint, unsigned region,
                         const std::string &expected) {
  return std::to_string(endpoint) + '\t' + std::to_string(region) +
         "\t100\t100\t" + std::to_string(300 + endpoint) + '\t' +
         std::to_string(400 + endpoint) + "\t65537\t65538\treq.hex\t" +
         expected + "\t276\n";
}

std::string mixed_round(unsigned round, const std::string &a,
                        const std::string &b) {
  return "{\"round\":" + std::to_string(round) +
         ",\"responses\":[{\"endpoint\":1,\"region\":0,\"payload\":\"" + a +
         "\"},{\"endpoint\":2,\"region\":1,\"payload\":\"" + b + "\"}]}\n";
}

const std::string mixed_setup =
    "{\"kind\":\"setup\",\"streams\":2,\"setup\":true}\n";

std::string replay_group(unsigned group, unsigned service_cycles,
                         unsigned host_ns, const std::string &payload) {
  return "{\"group\":" + std::to_string(group) +
         ",\"host_ns\":" + std::to_string(host_ns) +
         ",\"service_samples\":1,\"service_cycles\":" +
         std::to_string(service_cycles) +
         ",\"routes\":[{\"capability\":302,\"dispatch_samples\":1,"
         "\"dispatch_cycles\":3,\"queue_samples\":1,\"queue_cycles\":2,"
         "\"return_samples\":1,\"return_cycles\":5,\"payload\":\"" +
         payload + "\"}]}\n";
}

json run(const fs::path &plan, const fs::path &results, bool expected_pass) {
  const auto report =
      qshell::check_hardware_test_results(plan.string(), results.string());
  assert(report.pass == expected_pass);
  const auto parsed = json::parse(report.json);
  assert(parsed.at("pass").get<bool>() == expected_pass);
  return parsed;
}

json check_named(const json &report, const std::string &name) {
  for (const auto &check : report.at("checks")) {
    if (check.at("name") == name) {
      return check;
    }
  }
  assert(false && "check missing from report");
  return {};
}

} // namespace

int main() {
  assert(std::abs(qshell::linear_quantile({1, 2, 3, 4}, 0.5) - 2.5) < 1e-9);
  assert(std::abs(qshell::linear_quantile({10, 0, 20}, 0.99) - 19.8) < 1e-9);
  assert(qshell::linear_quantile({7}, 0.99) == 7);

  const auto root = fs::temp_directory_path() /
                    ("qshell-hardware-test-results-" +
                     std::to_string(std::hash<std::string>{}(__FILE__)));
  fs::remove_all(root);
  const auto plan_dir = root / "plan";
  write(plan_dir / "expected/d3.hex", "0a0b\n0c0d\n");
  write(plan_dir / "expected/d9.hex", "# comment\nA1\nb2\n");
  write(plan_dir / "expected/latency.hex", "00112233\n00112244\n00112255\n");
  write(plan_dir / "manifests/place.tsv",
        "# endpoint region ...\n" + manifest_row(1, 0, "../expected/d3.hex") +
            manifest_row(2, 1, "../expected/d9.hex"));
  json plan{{"name", "fixture"},
            {"checks",
             {{{"name", "place"},
               {"kind", "mixed-replay"},
               {"manifest", "manifests/place.tsv"},
               {"output", "place.jsonl"}},
              {{"name", "latency"},
               {"kind", "replay"},
               {"expected", "expected/latency.hex"},
               {"records", 3},
               {"output", "latency.jsonl"}},
              {{"name", "latency-slower"},
               {"kind", "replay"},
               {"expected", "expected/latency.hex"},
               {"records", 3},
               {"baseline", "latency"},
               {"mode", "bounded"},
               {"scheduler", "bounded"},
               {"output", "latency-slower.jsonl"}},
              {{"name", "swap-window"},
               {"kind", "overlap"},
               {"output", "swap-window.json"}},
              {{"name", "link"}, {"kind", "link"}, {"output", "link.json"}},
              {{"name", "peer-d9"},
               {"kind", "peer-responses"},
               {"expected", "expected/d9.hex"},
               {"records", 2},
               {"output", "peer-responses.txt"},
               {"summary", "peer.json"}},
              {{"name", "peer-loopback"},
               {"kind", "peer-loopback"},
               {"records", 4},
               {"record_bytes", 4160},
               {"output", "peer-loopback.json"}},
              {{"name", "extra"},
               {"kind", "mixed-replay"},
               {"manifest", "manifests/place.tsv"},
               {"output", "extra.jsonl"},
               {"optional", true}}}}};
  write(plan_dir / "plan.json", plan.dump());
  const auto plan_path = plan_dir / "plan.json";

  // Known pass: byte-exact payloads (case-insensitive hex), spanning traffic.
  const auto pass = root / "pass";
  write(pass / "place.jsonl", mixed_setup + mixed_round(1, "0C0D", "b2") +
                                  mixed_round(0, "0a0b", "a1"));
  write(pass / "latency.jsonl",
        "{\"kind\":\"setup\",\"routes\":1,\"scheduler\":\"exclusive\","
        "\"shell_clock_cycle_ns\":4}\n" +
            replay_group(0, 100, 9000, "00112233") +
            replay_group(1, 110, 5000, "00112244") +
            replay_group(2, 120, 6000, "00112255"));
  write(pass / "latency-slower.jsonl",
        "{\"kind\":\"setup\",\"routes\":1,\"scheduler\":\"bounded\","
        "\"shell_clock_cycle_ns\":4}\n" +
            replay_group(0, 200, 9000, "00112233") +
            replay_group(1, 210, 7000, "00112244") +
            replay_group(2, 220, 8000, "00112255"));
  write(
      pass / "swap-window.json",
      R"({"traffic_start":100,"event_start":200,"event_end":300,"traffic_end":400})");
  const auto link = [](unsigned end_epoch, unsigned hard) {
    const auto status = [](unsigned epoch, unsigned hard_errors) {
      return json{{"link",
                   {{"link_up", true},
                    {"epoch", epoch},
                    {"hard_errors", hard_errors},
                    {"integrity_errors", 0},
                    {"rx_frames", 10},
                    {"tx_frames", 10}}}};
    };
    return json{
        {"board", {{"start", status(3, 0)}, {"end", status(end_epoch, hard)}}},
        {"partner", {{"start", status(5, 0)}, {"end", status(5, 0)}}}}
        .dump();
  };
  write(pass / "link.json", link(3, 0));
  write(pass / "peer-responses.txt", "1 B2\n0 a1\n");
  write(pass / "peer.json",
        R"({"round_trip_first_beat_ns":{"samples":2,"p50":1300,"p99":1500}})");
  const auto loopback = [](unsigned checked, unsigned mismatches,
                           unsigned dropped_after) {
    const auto bridge = [](unsigned dropped) {
      return json{{"link", {{"epoch", 2}}},
                  {"transmit_hold",
                   {{"dropped_packets", dropped},
                    {"max_frame_beats", 128},
                    {"held_beats", 0}}}};
    };
    return json{{"checked", checked},
                {"mismatches", mismatches},
                {"missing", 0},
                {"round_trip_first_beat_ns", {{"samples", 4}, {"p50", 2100}}},
                {"bridge_before", bridge(0)},
                {"bridge_after", bridge(dropped_after)}}
        .dump();
  };
  write(pass / "peer-loopback.json", loopback(4, 0, 0));
  // The optional check fails (output missing) without failing the run.
  auto report = run(plan_path, pass, true);
  auto place = check_named(report, "place");
  assert(place.at("byte_exact") == 4 && place.at("missing") == 0 &&
         place.at("mismatches") == 0);
  auto latency = check_named(report, "latency");
  const auto &service =
      latency.at("latency_ns").at("service_round_trip_per_record");
  assert(service.at("p50") == 440.0 && service.at("max") == 480.0);
  assert(std::abs(service.at("p99").get<double>() - 479.2) < 1e-9);
  // The first transfer is a warm-up and not part of the host time.
  assert(latency.at("latency_ns").at("host_round_trip").at("samples") == 2);
  assert(latency.at("latency_ns").at("dispatch").at("p50") == 12.0);
  const auto slower = check_named(report, "latency-slower");
  assert(slower.at("against_baseline_ns")
             .at("service_round_trip_per_record")
             .at("p50_delta") == 400.0);
  // The comparison names both scheduler modes.
  assert(slower.at("mode") == "bounded" && slower.at("scheduler") == "bounded");
  assert(slower.at("baseline_scheduler") == "exclusive" &&
         slower.at("same_scheduler") == false);
  assert(check_named(report, "link").at("board").at("epoch_stable") == true);
  assert(check_named(report, "peer-d9")
             .at("latency_ns")
             .at("round_trip_first_beat_ns")
             .at("p50") == 1300);
  const auto peer_loopback = check_named(report, "peer-loopback");
  assert(
      peer_loopback.at("pass") == true && peer_loopback.at("byte_exact") == 4 &&
      peer_loopback.at("latency_ns").at("round_trip_first_beat_ns").at("p50") ==
          2100);
  const auto extra = check_named(report, "extra");
  assert(extra.at("pass") == false && extra.at("optional") == true);

  // Known fail: one changed byte, one missing round, a short latency run and
  // traffic that ended before the event.
  const auto fail = root / "fail";
  write(fail / "place.jsonl", mixed_setup + mixed_round(0, "0a0b", "a0"));
  write(fail / "latency.jsonl", "{\"kind\":\"setup\",\"routes\":1}\n" +
                                    replay_group(0, 100, 9000, "00112233") +
                                    replay_group(1, 110, 5000, "00112245"));
  write(fail / "latency-slower.jsonl",
        "{\"kind\":\"setup\",\"routes\":1}\n" +
            replay_group(0, 100, 9000, "00112233") +
            replay_group(1, 110, 5000, "00112244") +
            replay_group(2, 120, 6000, "00112255") +
            replay_group(3, 130, 6000, "00112266"));
  write(
      fail / "swap-window.json",
      R"({"traffic_start":100,"event_start":200,"event_end":300,"traffic_end":250})");
  write(fail / "link.json", link(4, 1));
  write(fail / "peer-responses.txt", "0 a1\n0 a1\n");
  write(fail / "peer-loopback.json", loopback(4, 1, 1));
  report = run(plan_path, fail, false);
  assert(check_named(report, "link").at("pass") == false &&
         check_named(report, "link").at("board").at("hard_errors") == 1);
  assert(check_named(report, "peer-d9").at("missing") == 1 &&
         check_named(report, "peer-d9").at("unexpected") == 1);
  assert(check_named(report, "peer-loopback").at("pass") == false &&
         check_named(report, "peer-loopback").at("mismatches") == 1);
  place = check_named(report, "place");
  assert(place.at("pass") == false && place.at("mismatches") == 1 &&
         place.at("missing") == 2 && place.at("byte_exact") == 1);
  assert(place.at("first_mismatches").at(0).at("endpoint") == 2 &&
         place.at("first_mismatches").at(0).at("first_different_byte") == 0);
  latency = check_named(report, "latency");
  assert(latency.at("mismatches") == 1 && latency.at("missing") == 1);
  assert(check_named(report, "latency-slower").at("unexpected") == 1);
  assert(check_named(report, "swap-window").at("pass") == false);

  // Known fail: no output at all is reported per check, not thrown.
  const auto empty = root / "empty";
  fs::create_directories(empty);
  report = run(plan_path, empty, false);
  assert(check_named(report, "place").contains("error"));

  // A duplicated round is not a pass even when every payload matches.
  const auto duplicate = root / "duplicate";
  fs::copy(pass, duplicate);
  write(duplicate / "place.jsonl", mixed_setup + mixed_round(0, "0a0b", "a1") +
                                       mixed_round(1, "0c0d", "b2") +
                                       mixed_round(1, "0c0d", "b2"));
  report = run(plan_path, duplicate, false);
  assert(check_named(report, "place").at("unexpected") == 1);

  fs::remove_all(root);
  return 0;
}
