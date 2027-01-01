#include "qshell/hardware_test_results.hpp"

#include "qshell/qshell.hpp"
#include "qshell/replay_manifest.hpp"

#include <nlohmann/json.hpp>

#include <algorithm>
#include <cmath>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <map>
#include <set>
#include <stdexcept>

namespace qshell {
namespace {

using json = nlohmann::json;
namespace fs = std::filesystem;

constexpr std::size_t reported_mismatches = 5;

std::vector<std::string> read_hex_lines(const fs::path &path) {
  std::ifstream input(path);
  if (!input) {
    throw std::runtime_error("cannot read " + path.string());
  }
  std::vector<std::string> lines;
  std::string line;
  while (std::getline(input, line)) {
    const auto first = line.find_first_not_of(" \t\r");
    if (first == std::string::npos || line[first] == '#') {
      continue;
    }
    const auto last = line.find_last_not_of(" \t\r");
    auto text = line.substr(first, last - first + 1);
    std::transform(text.begin(), text.end(), text.begin(), [](char c) {
      return static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    });
    lines.push_back(std::move(text));
  }
  return lines;
}

std::vector<json> read_json_lines(const fs::path &path) {
  std::ifstream input(path);
  if (!input) {
    throw std::runtime_error("output file missing: " + path.string());
  }
  std::vector<json> rows;
  std::string line;
  std::size_t number = 0;
  while (std::getline(input, line)) {
    ++number;
    if (line.find_first_not_of(" \t\r") == std::string::npos) {
      continue;
    }
    try {
      rows.push_back(json::parse(line));
    } catch (const json::exception &) {
      throw std::runtime_error(path.string() + " line " +
                               std::to_string(number) + " is not JSON");
    }
  }
  return rows;
}

json mismatch_entry(json entry, const std::string &got,
                    const std::string &want) {
  if (got.size() != want.size()) {
    entry["got_bytes"] = got.size() / 2;
    entry["expected_bytes"] = want.size() / 2;
  } else {
    for (std::size_t i = 0; i < got.size(); i += 2) {
      if (got.compare(i, 2, want, i, 2) != 0) {
        entry["first_different_byte"] = i / 2;
        break;
      }
    }
  }
  return entry;
}

json check_mixed(const json &check, const fs::path &plan_dir,
                 const fs::path &results) {
  const fs::path manifest_path =
      plan_dir / check.at("manifest").get<std::string>();
  std::ifstream manifest_input(manifest_path);
  if (!manifest_input) {
    throw std::runtime_error("cannot read manifest " + manifest_path.string());
  }
  const auto streams = parse_replay_manifest(manifest_input);
  std::map<std::uint32_t, std::vector<std::string>> expected;
  std::size_t rounds = 0;
  for (const auto &stream : streams) {
    fs::path file = stream.expected_file;
    if (file.is_relative()) {
      file = manifest_path.parent_path() / file;
    }
    expected[stream.endpoint] = read_hex_lines(file);
    rounds = std::max(rounds, expected[stream.endpoint].size());
  }
  for (const auto &[endpoint, answers] : expected) {
    if (answers.size() != rounds) {
      throw std::runtime_error("manifest streams have unequal round counts");
    }
  }

  json result{{"expected_records", rounds * expected.size()},
              {"streams", expected.size()},
              {"expected_rounds", rounds}};
  std::size_t matched = 0, mismatches = 0, unexpected = 0, setup_lines = 0;
  std::set<std::size_t> seen_rounds;
  json first = json::array();
  std::map<std::size_t, std::map<std::uint32_t, std::string>> got;
  for (const auto &row :
       read_json_lines(results / check.at("output").get<std::string>())) {
    if (row.value("kind", "") == "setup") {
      ++setup_lines;
      continue;
    }
    if (!row.contains("round") || !row.contains("responses")) {
      continue;
    }
    const auto round = row.at("round").get<std::size_t>();
    if (round >= rounds || !seen_rounds.insert(round).second) {
      ++unexpected;
      continue;
    }
    for (const auto &response : row.at("responses")) {
      const auto endpoint = response.at("endpoint").get<std::uint32_t>();
      if (expected.count(endpoint) == 0 || got[round].count(endpoint) != 0) {
        ++unexpected;
        continue;
      }
      got[round][endpoint] = response.at("payload").get<std::string>();
    }
  }
  for (std::size_t round = 0; round < rounds; ++round) {
    for (const auto &[endpoint, answers] : expected) {
      const auto round_it = got.find(round);
      if (round_it == got.end() || round_it->second.count(endpoint) == 0) {
        continue;
      }
      auto payload = round_it->second.at(endpoint);
      std::transform(payload.begin(), payload.end(), payload.begin(),
                     [](char c) {
                       return static_cast<char>(
                           std::tolower(static_cast<unsigned char>(c)));
                     });
      if (payload == answers[round]) {
        ++matched;
      } else {
        ++mismatches;
        if (first.size() < reported_mismatches) {
          first.push_back(
              mismatch_entry({{"round", round}, {"endpoint", endpoint}},
                             payload, answers[round]));
        }
      }
    }
  }
  const auto expected_records = rounds * expected.size();
  const auto missing = expected_records - matched - mismatches;
  result["records"] = matched + mismatches;
  result["byte_exact"] = matched;
  result["mismatches"] = mismatches;
  result["missing"] = missing;
  result["unexpected"] = unexpected;
  result["first_mismatches"] = first;
  result["pass"] = setup_lines == 1 && missing == 0 && mismatches == 0 &&
                   unexpected == 0 && expected_records > 0;
  if (setup_lines != 1) {
    result["error"] =
        "expected one setup line, found " + std::to_string(setup_lines);
  }
  return result;
}

json percentiles(const std::vector<double> &values) {
  if (values.empty()) {
    return json{{"samples", 0}};
  }
  return json{{"samples", values.size()},
              {"p50", linear_quantile(values, 0.50)},
              {"p99", linear_quantile(values, 0.99)},
              {"max", *std::max_element(values.begin(), values.end())}};
}

json check_replay(const json &check, const fs::path &plan_dir,
                  const fs::path &results) {
  auto answers =
      read_hex_lines(plan_dir / check.at("expected").get<std::string>());
  const auto records = check.value("records", answers.size());
  if (records == 0 || answers.size() < records) {
    throw std::runtime_error("expected results hold " +
                             std::to_string(answers.size()) +
                             " records, plan needs " + std::to_string(records));
  }
  answers.resize(records);

  const auto rows =
      read_json_lines(results / check.at("output").get<std::string>());
  double cycle_ns = 4.0;
  std::size_t setup_lines = 0, index = 0, matched = 0, mismatches = 0,
              unexpected = 0;
  json first = json::array();
  std::vector<double> service, host, dispatch, queue, ret;
  bool first_group = true;
  json scheduler = nullptr;
  for (const auto &row : rows) {
    if (row.value("kind", "") == "setup") {
      ++setup_lines;
      cycle_ns = row.value("shell_clock_cycle_ns", cycle_ns);
      if (row.contains("scheduler")) {
        scheduler = row.at("scheduler");
      }
      continue;
    }
    if (!row.contains("group") || !row.contains("routes")) {
      continue;
    }
    const auto samples = row.value("service_samples", 0.0);
    if (samples > 0) {
      service.push_back(row.value("service_cycles", 0.0) / samples * cycle_ns);
    }
    // The first transfer warms the host path; it is excluded from host time.
    if (!first_group) {
      host.push_back(row.value("host_ns", 0.0));
    }
    first_group = false;
    for (const auto &route : row.at("routes")) {
      for (const auto &[name, values] :
           {std::pair<const char *, std::vector<double> *>{"dispatch",
                                                           &dispatch},
            {"queue", &queue},
            {"return", &ret}}) {
        if (route.value(std::string(name) + "_samples", 0) == 1) {
          values->push_back(route.value(std::string(name) + "_cycles", 0.0) *
                            cycle_ns);
        }
      }
      if (index >= records) {
        ++unexpected;
        ++index;
        continue;
      }
      auto payload = route.at("payload").get<std::string>();
      std::transform(payload.begin(), payload.end(), payload.begin(),
                     [](char c) {
                       return static_cast<char>(
                           std::tolower(static_cast<unsigned char>(c)));
                     });
      if (payload == answers[index]) {
        ++matched;
      } else {
        ++mismatches;
        if (first.size() < reported_mismatches) {
          first.push_back(
              mismatch_entry({{"record", index}}, payload, answers[index]));
        }
      }
      ++index;
    }
  }
  const auto missing = records - matched - mismatches;
  json result{{"expected_records", records},
              {"records", matched + mismatches},
              {"byte_exact", matched},
              {"mismatches", mismatches},
              {"missing", missing},
              {"unexpected", unexpected},
              {"first_mismatches", first},
              {"latency_ns",
               {{"service_round_trip_per_record", percentiles(service)},
                {"host_round_trip", percentiles(host)},
                {"dispatch", percentiles(dispatch)},
                {"queue", percentiles(queue)},
                {"return", percentiles(ret)}}}};
  // The scheduler mode the service ran, as the replay read it from the
  // board, against the mode the test declares.
  result["scheduler"] = scheduler;
  if (check.contains("mode")) {
    result["mode"] = check.at("mode");
  }
  const bool scheduler_ok =
      !check.contains("scheduler") || scheduler == check.at("scheduler");
  result["pass"] = setup_lines == 1 && missing == 0 && mismatches == 0 &&
                   unexpected == 0 && scheduler_ok;
  if (setup_lines != 1) {
    result["error"] =
        "expected one setup line, found " + std::to_string(setup_lines);
  } else if (!scheduler_ok) {
    result["error"] = "the service ran scheduler " + scheduler.dump() +
                      ", the test declares " + check.at("scheduler").dump();
  }
  return result;
}

// A decoder-service scenario: the outcome of every action, as the runner
// recorded it, against what the plan expects.
json check_service(const json &check, const fs::path &results) {
  std::map<std::size_t, json> events;
  for (const auto &row :
       read_json_lines(results / check.at("events").get<std::string>())) {
    events[row.at("index").get<std::size_t>()] = row;
  }
  std::map<std::string, json> routes;
  const auto listed = [](const json &event, std::uint32_t capability) {
    if (!event.contains("list") || !event.at("list").is_object()) {
      return false;
    }
    for (const auto &route : event.at("list").at("routes")) {
      if (route.at("capability").get<std::uint32_t>() == capability) {
        return true;
      }
    }
    return false;
  };
  json actions = json::array();
  bool pass = true;
  for (const auto &action : check.at("actions")) {
    const auto index = action.at("index").get<std::size_t>();
    const auto kind = action.at("kind").get<std::string>();
    json result{{"index", index}, {"kind", kind}};
    std::string error;
    const auto found = events.find(index);
    if (found == events.end()) {
      error = "did not run";
    } else {
      const auto &event = found->second;
      if (kind == "start") {
        const auto mode = action.at("mode").get<std::string>();
        if (mode == "foreign-state") {
          if (event.value("ready", true) || event.value("exit", 0) == 0) {
            error = "the service started on another shell's state";
          }
          result["message"] = event.value("message", "");
        } else if (!event.contains("ready") ||
                   !event.at("ready").value("ready", false)) {
          error = "the service did not start";
        } else if (mode == "restart") {
          // Every slot keeps the decoder it held when the service stopped.
          const auto &before = event.at("before").at("slots");
          const auto &after = event.at("ready").at("slots");
          for (std::size_t slot = 0; slot < before.size(); ++slot) {
            if (!before.at(slot).at("decoder").is_null() &&
                (slot >= after.size() || after.at(slot).at("decoder") !=
                                             before.at(slot).at("decoder"))) {
              error = "slot " + std::to_string(slot) + " lost its decoder";
            }
          }
          result["slots"] = after;
        }
      } else if (kind == "stop") {
        if (action.at("signal") == "term" && event.value("exit", -1) != 0) {
          error = "the service did not stop cleanly";
        }
      } else if (kind == "request") {
        const auto &response = event.at("response");
        const auto &expect = action.at("expect");
        const auto client = action.at("client").get<std::string>();
        result["client"] = client;
        if (expect.at("refused").get<bool>()) {
          if (response.value("ok", true) ||
              response.value("error", std::string{}) != "refused" ||
              event.value("exit", 0) != 4) {
            error = "the request was not refused";
          }
          result["message"] = response.value("message", "");
        } else if (!response.value("ok", false)) {
          error = "refused: " + response.value("message", std::string{});
        } else {
          const auto &route = response.at("route");
          routes[client] = route;
          result["route"] = {{"capability", route.at("capability")},
                             {"region", route.at("region")},
                             {"decoder", route.at("decoder")},
                             {"shared", route.at("shared")},
                             {"reconfigured", route.at("reconfigured")},
                             {"reconfigure_ns", route.at("reconfigure_ns")}};
          if (!expect.at("reconfigured").is_null() &&
              route.at("reconfigured") != expect.at("reconfigured")) {
            error = std::string("expected ") +
                    (expect.at("reconfigured").get<bool>() ? "a" : "no") +
                    " reconfiguration";
          }
          if (!expect.at("shares_with").is_null()) {
            const auto &other = routes.at(expect.at("shares_with"));
            if (!route.at("shared").get<bool>() ||
                route.at("region") != other.at("region") ||
                route.at("artifact_id") != other.at("artifact_id")) {
              error = "does not share the decoder of " +
                      expect.at("shares_with").get<std::string>();
            }
          }
          if (!expect.at("same_slot_as").is_null() &&
              route.at("region") !=
                  routes.at(expect.at("same_slot_as")).at("region")) {
            error = "not in the slot of " +
                    expect.at("same_slot_as").get<std::string>();
          }
          if (!listed(event, route.at("capability").get<std::uint32_t>())) {
            error = "the service does not list the route";
          }
          if (action.contains("output") &&
              (!event.contains("decoded") || event.at("decoded").is_null())) {
            error = "the client did not decode";
          }
        }
      } else if (kind == "crash" || kind == "release") {
        const auto client = action.at("client").get<std::string>();
        result["client"] = client;
        const auto capability =
            routes.at(client).at("capability").get<std::uint32_t>();
        if (listed(event, capability)) {
          error = "the route of " + client + " was not released";
        }
        if (kind == "release" && event.value("exit", -1) != 0) {
          error = "the client did not release cleanly";
        }
      }
    }
    result["pass"] = error.empty();
    if (!error.empty()) {
      result["error"] = error;
      pass = false;
    }
    actions.push_back(result);
  }
  return {{"pass", pass}, {"actions", actions}};
}

json check_overlap(const json &check, const fs::path &results) {
  const fs::path path = results / check.at("output").get<std::string>();
  std::ifstream input(path);
  if (!input) {
    throw std::runtime_error("output file missing: " + path.string());
  }
  const auto window = json::parse(input);
  const auto traffic_start = window.at("traffic_start").get<std::int64_t>();
  const auto traffic_end = window.at("traffic_end").get<std::int64_t>();
  const auto event_start = window.at("event_start").get<std::int64_t>();
  const auto event_end = window.at("event_end").get<std::int64_t>();
  return json{{"traffic_before_event_ns", event_start - traffic_start},
              {"traffic_after_event_ns", traffic_end - event_end},
              {"pass", traffic_start < event_start && traffic_end > event_end &&
                           event_start <= event_end}};
}

json check_link(const json &check, const fs::path &results) {
  const fs::path path = results / check.at("output").get<std::string>();
  std::ifstream input(path);
  if (!input) {
    throw std::runtime_error("output file missing: " + path.string());
  }
  const auto sides = json::parse(input);
  json result{{"pass", !sides.empty()}};
  for (const auto &[side, status] : sides.items()) {
    const auto &start = status.at("start").at("link");
    const auto &end = status.at("end").at("link");
    const bool epoch_stable = start.at("epoch") == end.at("epoch");
    const auto hard = end.at("hard_errors").get<std::uint64_t>();
    const auto integrity = end.at("integrity_errors").get<std::uint64_t>();
    const bool up = end.at("link_up").get<bool>();
    result[side] = {
        {"link_up", up},
        {"epoch_stable", epoch_stable},
        {"hard_errors", hard},
        {"integrity_errors", integrity},
        {"rx_frames", end.value("rx_frames", 0) - start.value("rx_frames", 0)},
        {"tx_frames", end.value("tx_frames", 0) - start.value("tx_frames", 0)}};
    if (!up || !epoch_stable || hard != 0 || integrity != 0) {
      result["pass"] = false;
    }
  }
  return result;
}

// `qshell peer-partner --responses` writes "<shot> <hex>" lines; the last
// field of a line is the payload.
json check_peer_responses(const json &check, const fs::path &plan_dir,
                          const fs::path &results) {
  auto answers =
      read_hex_lines(plan_dir / check.at("expected").get<std::string>());
  const auto records = check.value("records", answers.size());
  if (records == 0 || answers.size() < records) {
    throw std::runtime_error("expected results hold " +
                             std::to_string(answers.size()) +
                             " records, plan needs " + std::to_string(records));
  }
  answers.resize(records);
  std::map<std::size_t, std::string> got;
  std::size_t unexpected = 0;
  for (const auto &line :
       read_hex_lines(results / check.at("output").get<std::string>())) {
    const auto space = line.find_last_of(" \t");
    if (space == std::string::npos) {
      ++unexpected;
      continue;
    }
    const auto shot = std::stoull(line.substr(0, line.find_first_of(" \t")));
    if (shot >= records || !got.emplace(shot, line.substr(space + 1)).second) {
      ++unexpected;
    }
  }
  std::size_t matched = 0, mismatches = 0;
  json first = json::array();
  for (const auto &[shot, payload] : got) {
    if (payload == answers[shot]) {
      ++matched;
    } else {
      ++mismatches;
      if (first.size() < reported_mismatches) {
        first.push_back(
            mismatch_entry({{"shot", shot}}, payload, answers[shot]));
      }
    }
  }
  json result{{"expected_records", records},
              {"records", matched + mismatches},
              {"byte_exact", matched},
              {"mismatches", mismatches},
              {"missing", records - matched - mismatches},
              {"unexpected", unexpected},
              {"first_mismatches", first}};
  result["pass"] = matched == records && unexpected == 0;
  if (check.contains("summary")) {
    std::ifstream summary_input(results /
                                check.at("summary").get<std::string>());
    if (summary_input) {
      const auto summary = json::parse(summary_input);
      for (const auto *key :
           {"round_trip_first_beat_ns", "round_trip_last_beat_ns",
            "host_batch_round_trip_ns"}) {
        if (summary.contains(key)) {
          result["latency_ns"][key] = summary.at(key);
        }
      }
    }
  }
  return result;
}

std::string read_file(const fs::path &path, const char *what) {
  std::ifstream input(path, std::ios::binary);
  if (!input) {
    throw std::runtime_error(std::string(what) + " missing: " + path.string());
  }
  return std::string(std::istreambuf_iterator<char>(input), {});
}

// Output files compared byte for byte with expected files (console steps).
json check_files(const json &check, const fs::path &plan_dir,
                 const fs::path &results) {
  json files = json::array();
  bool pass = !check.at("files").empty();
  for (const auto &entry : check.at("files")) {
    const auto output = entry.at("output").get<std::string>();
    json file{{"output", output}};
    try {
      const auto want = read_file(
          plan_dir / entry.at("expected").get<std::string>(), "expected file");
      const auto got = read_file(results / output, "output file");
      const auto lines = [](const std::string &text) {
        return std::count(text.begin(), text.end(), '\n');
      };
      file["bytes"] = got.size();
      file["lines"] = lines(got);
      file["expected_bytes"] = want.size();
      file["expected_lines"] = lines(want);
      file["byte_exact"] = got == want;
      if (got != want) {
        const auto first =
            std::mismatch(got.begin(), got.end(), want.begin(), want.end())
                .first;
        file["first_different_line"] = 1 + std::count(got.begin(), first, '\n');
        pass = false;
      }
    } catch (const std::exception &error) {
      file["error"] = error.what();
      file["byte_exact"] = false;
      pass = false;
    }
    files.push_back(std::move(file));
  }
  json result{{"files", files}, {"pass", pass}};
  if (check.contains("summary")) {
    std::ifstream summary_input(results /
                                check.at("summary").get<std::string>());
    if (summary_input) {
      result["summary"] = json::parse(summary_input);
    }
  }
  return result;
}

// `qshell peer-partner` in loopback mode compares every returned record with
// the one it sent, byte for byte; its summary is the result. The bridge
// latency fields are reported, never gated.
json check_peer_loopback(const json &check, const fs::path &results) {
  const fs::path path = results / check.at("output").get<std::string>();
  std::ifstream input(path);
  if (!input) {
    throw std::runtime_error("output file missing: " + path.string());
  }
  const auto summary = json::parse(input);
  const auto records = check.at("records").get<std::uint64_t>();
  const auto checked = summary.at("checked").get<std::uint64_t>();
  const auto mismatches = summary.at("mismatches").get<std::uint64_t>();
  const auto missing = summary.at("missing").get<std::uint64_t>();
  const auto &before = summary.at("bridge_before");
  const auto &after = summary.at("bridge_after");
  const bool epoch_stable =
      before.at("link").at("epoch") == after.at("link").at("epoch");
  json result{{"expected_records", records},
              {"record_bytes", check.value("record_bytes", 0)},
              {"byte_exact", checked - std::min(checked, mismatches)},
              {"mismatches", mismatches},
              {"missing", missing},
              {"epoch_stable", epoch_stable}};
  bool dropped = false;
  if (after.contains("transmit_hold") && !after.at("transmit_hold").is_null()) {
    const auto &hold = after.at("transmit_hold");
    result["transmit_hold"] = hold;
    dropped = hold.at("dropped_packets") !=
              before.at("transmit_hold").at("dropped_packets");
  } else {
    // The partner sends each record as the host's DMA delivers it.
    result["transmit_hold"] = nullptr;
  }
  result["pass"] = checked == records && mismatches == 0 && missing == 0 &&
                   epoch_stable && !dropped;
  for (const auto *key : {"round_trip_first_beat_ns", "round_trip_last_beat_ns",
                          "host_batch_round_trip_ns"}) {
    if (summary.contains(key)) {
      result["latency_ns"][key] = summary.at(key);
    }
  }
  return result;
}

} // namespace

double linear_quantile(std::vector<double> values, double q) {
  if (values.empty()) {
    throw std::runtime_error("quantile of no values");
  }
  std::sort(values.begin(), values.end());
  const double position = q * static_cast<double>(values.size() - 1);
  const auto lower = static_cast<std::size_t>(std::floor(position));
  const auto upper = std::min(lower + 1, values.size() - 1);
  const double fraction = position - static_cast<double>(lower);
  return values[lower] + (values[upper] - values[lower]) * fraction;
}

hardware_test_result_report
check_hardware_test_results(const std::string &plan_path,
                            const std::string &results_dir) {
  std::ifstream plan_input(plan_path);
  if (!plan_input) {
    throw std::runtime_error("cannot read plan " + plan_path);
  }
  const auto plan = json::parse(plan_input);
  const fs::path plan_dir = fs::path(plan_path).parent_path();
  const fs::path results = results_dir;

  json report{{"plan", plan_path}, {"results", results_dir}};
  if (plan.contains("name")) {
    report["test"] = plan.at("name");
  }
  json checks = json::array();
  bool pass = true;
  std::map<std::string, json> latency_by_name, scheduler_by_name;
  for (const auto &check : plan.at("checks")) {
    const auto name = check.at("name").get<std::string>();
    const auto kind = check.at("kind").get<std::string>();
    const bool optional = check.value("optional", false);
    json result;
    try {
      if (kind == "mixed-replay") {
        result = check_mixed(check, plan_dir, results);
      } else if (kind == "replay") {
        result = check_replay(check, plan_dir, results);
        latency_by_name[name] = result.at("latency_ns");
        scheduler_by_name[name] = result.at("scheduler");
      } else if (kind == "overlap") {
        result = check_overlap(check, results);
      } else if (kind == "link") {
        result = check_link(check, results);
      } else if (kind == "peer-responses") {
        result = check_peer_responses(check, plan_dir, results);
      } else if (kind == "peer-loopback") {
        result = check_peer_loopback(check, results);
      } else if (kind == "files") {
        result = check_files(check, plan_dir, results);
      } else if (kind == "service") {
        result = check_service(check, results);
      } else {
        throw std::runtime_error("unknown check kind " + kind);
      }
    } catch (const std::exception &error) {
      result = json{{"pass", false}, {"error", error.what()}};
    }
    result["name"] = name;
    result["kind"] = kind;
    result["output"] = check.value("output", "");
    if (optional) {
      result["optional"] = true;
    }
    if (check.contains("baseline")) {
      const auto baseline = check.at("baseline").get<std::string>();
      result["baseline"] = baseline;
    }
    if (!result.at("pass").get<bool>() && !optional) {
      pass = false;
    }
    checks.push_back(std::move(result));
  }
  // Latency comparisons are reported, never gated.
  for (auto &result : checks) {
    if (!result.contains("baseline") || !result.contains("latency_ns")) {
      continue;
    }
    const auto it =
        latency_by_name.find(result.at("baseline").get<std::string>());
    if (it == latency_by_name.end()) {
      continue;
    }
    json comparison;
    for (const auto *metric :
         {"service_round_trip_per_record", "host_round_trip"}) {
      const auto &mine = result.at("latency_ns").at(metric);
      const auto &theirs = it->second.at(metric);
      if (mine.contains("p50") && theirs.contains("p50")) {
        comparison[metric] = {
            {"p50_delta",
             mine.at("p50").get<double>() - theirs.at("p50").get<double>()},
            {"p99_delta",
             mine.at("p99").get<double>() - theirs.at("p99").get<double>()}};
      }
    }
    result["against_baseline_ns"] = comparison;
    // A comparison across scheduler modes includes the mode difference.
    result["baseline_scheduler"] =
        scheduler_by_name[result.at("baseline").get<std::string>()];
    result["same_scheduler"] =
        result.at("baseline_scheduler") == result.at("scheduler");
  }
  report["checks"] = checks;
  report["pass"] = pass;
  return {pass, report.dump(1)};
}

} // namespace qshell
