#pragma once

#include "qshell/host_os.hpp"

#include <stdexcept>
#include <string>
#include <vector>

namespace qshell::os {

class catalog_error : public std::runtime_error {
public:
  using std::runtime_error::runtime_error;
};

decoder_contract parse_decoder_contract(const std::string &json_text);
decoder_contract load_decoder_contract(const std::string &path);
void validate_decoder_contract(const decoder_contract &contract);

class decoder_catalog {
public:
  void register_artifact(decoder_contract contract);
  const decoder_contract *find(const std::string &artifact_id) const noexcept;
  const std::vector<decoder_contract> &artifacts() const noexcept {
    return artifacts_;
  }

private:
  std::vector<decoder_contract> artifacts_;
};

} // namespace qshell::os
