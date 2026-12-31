"""Decoder contracts: the fixtures validate against the schema; invalid variants do not."""

import copy
import json
import pathlib
import sys

import jsonschema

root = pathlib.Path(sys.argv[1])
schema = json.loads((root / "contracts/decoder-contract.schema.json").read_text())
validator = jsonschema.Draft202012Validator(schema)
values = []
for fixture in sorted((root / "contracts/fixtures").glob("*.json")):
    value = json.loads(fixture.read_text())
    validator.validate(value)
    values.append(value)

generic = copy.deepcopy(values[0])
generic["service"]["family"] = "future-decoder-family"
validator.validate(generic)

by_name = {value["service"]["name"]: value for value in values}
invalid_values = []
unknown = copy.deepcopy(values[0])
unknown["unknown"] = True
invalid_values.append(unknown)
wrong_class = copy.deepcopy(values[0])
wrong_class["correction_interface"]["record_classes"] = ["syndrome"]
invalid_values.append(wrong_class)
unbounded_exclusive = copy.deepcopy(by_name["synthetic-exclusive-d3"])
unbounded_exclusive["queue_model"]["max_streams"] = 2
invalid_values.append(unbounded_exclusive)
version_two_without_coprocessor = copy.deepcopy(by_name["qshell-loopback"])
version_two_without_coprocessor["contract_version"] = 2
invalid_values.append(version_two_without_coprocessor)
missing_coprocessor = copy.deepcopy(by_name["hybrid-coprocessor-fixture"])
del missing_coprocessor["auxiliary"]["coprocessor"]
invalid_values.append(missing_coprocessor)
for invalid in invalid_values:
    assert not validator.is_valid(invalid)
