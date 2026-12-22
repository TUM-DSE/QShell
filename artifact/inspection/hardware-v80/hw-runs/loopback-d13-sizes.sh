#!/usr/bin/env bash
# QShell alone (loopback partial) with Helios d13-sized records: 145-byte
# requests (3 beats) and 731-byte payloads (13 beats, the d13 correction size).
set -euo pipefail
base=/home/theo/research/qshell-project/.build/rebuttal-v80
TAG=d- LOOPBACK_SIZES="145 731" LOOPBACK_PDI=$base/amy-deploy/images/loopback-fast-path-vfpga_c0_0.pdi \
  bash "$base/hw-runs/loopback.sh"
