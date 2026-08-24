#include "qshell/evaluation.hpp"

#include <fstream>
#include <iostream>

int main(int argc, char **argv) {
  if (argc < 2 || argc > 3) {
    std::cerr << "usage: qshell-evaluate SCENARIO.json [RESULT.json]\n";
    return 2;
  }
  try {
    const auto scenario = qshell::evaluation::load_scenario(argv[1]);
    const auto result = qshell::evaluation::simulator{}.run(scenario);
    if (argc == 2) {
      qshell::evaluation::write_result_json(result, std::cout);
    } else {
      std::ofstream output(argv[2]);
      if (!output) {
        throw qshell::evaluation::simulation_error(
            "failed to open result path");
      }
      qshell::evaluation::write_result_json(result, output);
    }
  } catch (const std::exception &error) {
    std::cerr << "qshell-evaluate: " << error.what() << '\n';
    return 1;
  }
  return 0;
}
