#include "qshell/qshell.hpp"

#include <cassert>
#include <vector>

int main() {
  qshell::decoder_manifest manifest;
  manifest.name = "helios";
  manifest.distance = 21;
  manifest.syndrome_schema.id = "surface/dense-detectors";
  manifest.correction_schema.id = "surface/sparse-updates";
  manifest.timing.decoder_latency_ns = 150;
  manifest.timing.service_rate_per_second = 1000000;
  manifest.timing.max_streams = 1;

  qshell::decoder_request request;
  request.distance = 21;
  request.deadline_ns = 1000;
  request.syndrome_schema.id = "surface/dense-detectors";
  request.correction_schema.id = "surface/sparse-updates";

  assert(qshell::compatible(manifest, request));
  request.deadline_ns = 100;
  assert(!qshell::compatible(manifest, request));

  qshell::record rec;
  rec.header.context_id = 0x1234;
  rec.header.round_id = 0x89abcdef;
  rec.header.schema_id = 0x4567;
  rec.header.flags = qshell::flag_end_of_round;
  rec.header.route_id = 0x7777;
  rec.payload = {0x01, 0x02, 0xaa};

  const auto bytes = qshell::encode_record(rec);
  const std::vector<std::uint8_t> expected = {
      0x34, 0x12,
      0xef, 0xcd, 0xab, 0x89,
      0x67, 0x45,
      0x01,
      0x77, 0x77,
      0x01,
      0x01, 0x02, 0xaa,
  };
  assert(bytes == expected);

  const auto decoded = qshell::decode_record(bytes);
  assert(decoded.header.context_id == rec.header.context_id);
  assert(decoded.header.round_id == rec.header.round_id);
  assert(decoded.header.schema_id == rec.header.schema_id);
  assert(decoded.header.flags == rec.header.flags);
  assert(decoded.header.route_id == rec.header.route_id);
  assert(decoded.header.abi_version == rec.header.abi_version);
  assert(decoded.payload == rec.payload);

  assert(qshell::parse_hex_bytes("0x0102 aa") == std::vector<std::uint8_t>({0x01, 0x02, 0xaa}));
}
