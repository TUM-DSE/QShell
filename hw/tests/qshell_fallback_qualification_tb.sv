`timescale 1ns / 1ps

// Combinational differential test of the production dispatcher's qualification
// boundary. State injection deliberately avoids admission sanitizing duplicate
// endpoints; end-to-end round/commit behavior is tested by the dispatcher model.
module tb;
    parameter int SERVICE_SLOTS = 3;
    `include "qshell_abi_generated.svh"
    logic [SERVICE_SLOTS-1:0] valid, available, quarantined, configured;
    logic [SERVICE_SLOTS-1:0][31:0] endpoint, generation, capacity;
    logic route_valid, enabled, fallback_valid, health_valid;
    logic [31:0] active_endpoint, fallback_endpoint, active_generation;
    logic [31:0] fallback_generation, version, queue_limit;
    logic [31:0] health_version, health_generation;
    int checks = 0;
    int reason_hits[256];
    qshell_route_config route_config();
    qshell_correction_ownership correction_ownership();
    qshell_route_dispatcher #(
        .ROUTE_SLOTS(1), .SERVICE_SLOTS(SERVICE_SLOTS),
        .MAX_RECORD_BEATS(2), .OWNERSHIP_SLOTS_PER_ROUTE(2), .QUEUE_DEPTH(8)
    ) dut (
        .aclk(1'b0), .aresetn(1'b1), .route_config(route_config),
        .correction_ownership(correction_ownership),
        .service_state_valid(valid), .service_endpoint_id(endpoint),
        .service_available(available), .service_quarantined(quarantined),
        .service_generation(generation), .service_scheduler_configured(configured),
        .service_scheduler_max_records(capacity)
    );

    // Original first-match integer-index algorithm, intentionally independent
    // of the implementation's per-service predicates and boolean reductions.
    task automatic check(input string label, input int expected = -1);
        int active_slot, fallback_slot;
        logic [7:0] reason;
        active_slot = -1;
        fallback_slot = -1;
        for (int slot = 0; slot < SERVICE_SLOTS; slot++) begin
            if (valid[slot] && endpoint[slot] == active_endpoint && active_slot < 0)
                active_slot = slot;
            if (valid[slot] && endpoint[slot] == fallback_endpoint && fallback_slot < 0)
                fallback_slot = slot;
        end
        reason = 0;
        if (route_valid && enabled && fallback_valid && version != 32'hffff_ffff &&
            fallback_slot >= 0 && available[fallback_slot] &&
            !quarantined[fallback_slot] &&
            generation[fallback_slot] == fallback_generation && queue_limit <= 8 &&
            (!configured[fallback_slot] || queue_limit <= capacity[fallback_slot])) begin
            if (active_slot >= 0 && quarantined[active_slot])
                reason = QSHELL_ROUTE_CHANGE_REASON_SERVICE_QUARANTINED;
            else if (active_slot < 0 || !available[active_slot])
                reason = QSHELL_ROUTE_CHANGE_REASON_SERVICE_UNAVAILABLE;
            else if (generation[active_slot] != active_generation)
                reason = QSHELL_ROUTE_CHANGE_REASON_SERVICE_GENERATION_CHANGED;
            else if (health_valid && health_version == version &&
                     health_generation == active_generation)
                reason = QSHELL_ROUTE_CHANGE_REASON_LATENCY_THRESHOLD;
        end
        // The clock is held low: inject the current registered state without
        // advancing or replacing any sequential dispatcher behavior.
        dut.route_valid[0] = route_valid;
        dut.route_enabled[0] = enabled;
        dut.route_fallback_valid[0] = fallback_valid;
        dut.route_active_endpoint[0] = active_endpoint;
        dut.route_fallback_endpoint[0] = fallback_endpoint;
        dut.route_service_generation[0] = active_generation;
        dut.route_fallback_service_generation[0] = fallback_generation;
        dut.route_active_version[0] = version;
        dut.route_queue_limit[0] = queue_limit;
        force dut.route_health_event_valid = health_valid;
        force dut.route_health_event_route_version = health_version;
        force dut.route_health_event_service_generation = health_generation;
        #1;
        if (expected >= 0 && reason != expected)
            $fatal(1, "%s: oracle %0d != directed expectation %0d", label, reason, expected);
        if (dut.automatic_fallback_condition[0] !== (reason != 0) ||
            dut.automatic_fallback_reason[0] !== reason)
            $fatal(1, "%s check %0d: got condition %b/reason %0d, expected %0d",
                   label, checks, dut.automatic_fallback_condition[0],
                   dut.automatic_fallback_reason[0], reason);
        checks++;
        reason_hits[reason]++;
    endtask

    task automatic baseline;
        valid = '1; available = '1; quarantined = '0; configured = '1;
        for (int slot = 0; slot < SERVICE_SLOTS; slot++) begin
            endpoint[slot] = 100 + slot; generation[slot] = 7; capacity[slot] = 8;
        end
        route_valid = 1; enabled = 1; fallback_valid = 1;
        active_endpoint = 100; fallback_endpoint = 100 + SERVICE_SLOTS - 1;
        active_generation = 7; fallback_generation = 7; version = 12; queue_limit = 8;
        health_valid = 1; health_version = 12; health_generation = 7;
    endtask

    initial begin
        baseline(); check("last slot latency", QSHELL_ROUTE_CHANGE_REASON_LATENCY_THRESHOLD);
        fallback_endpoint = 999; check("missing fallback", 0);
        baseline(); valid[SERVICE_SLOTS-1] = 0; check("invalid fallback", 0);
        baseline(); available[SERVICE_SLOTS-1] = 0; check("unavailable fallback", 0);
        baseline(); quarantined[SERVICE_SLOTS-1] = 1; check("quarantined fallback", 0);
        baseline(); generation[SERVICE_SLOTS-1] = 8; check("stale fallback", 0);
        baseline(); queue_limit = 9; check("queue depth exceeded", 0);
        baseline(); capacity[SERVICE_SLOTS-1] = 7; check("capacity exceeded", 0);
        configured[SERVICE_SLOTS-1] = 0;
        check("unconfigured scheduler ignores capacity", QSHELL_ROUTE_CHANGE_REASON_LATENCY_THRESHOLD);
        baseline(); queue_limit = 0; capacity[SERVICE_SLOTS-1] = 0;
        check("zero capacity equality", QSHELL_ROUTE_CHANGE_REASON_LATENCY_THRESHOLD);
        baseline(); queue_limit = 32'hffff_ffff; check("unsigned queue bound", 0);
        baseline(); version = 32'hffff_ffff; check("exhausted version", 0);
        baseline(); health_version++; check("stale health version", 0);
        baseline(); health_generation++; check("stale health generation", 0);
        baseline(); route_valid = 0; check("invalid route", 0);
        baseline(); enabled = 0; check("disabled route", 0);
        baseline(); fallback_valid = 0; check("no fallback", 0);
        if (SERVICE_SLOTS > 1) begin
            baseline(); quarantined[0] = 1; available[0] = 0; active_generation++;
            check("quarantine before unavailable generation latency", QSHELL_ROUTE_CHANGE_REASON_SERVICE_QUARANTINED);
            quarantined[0] = 0;
            check("unavailable before generation latency", QSHELL_ROUTE_CHANGE_REASON_SERVICE_UNAVAILABLE);
            available[0] = 1;
            check("generation before latency", QSHELL_ROUTE_CHANGE_REASON_SERVICE_GENERATION_CHANGED);
            active_endpoint = 999;
            check("missing active", QSHELL_ROUTE_CHANGE_REASON_SERVICE_UNAVAILABLE);
            baseline(); valid[0] = 0;
            check("invalid active", QSHELL_ROUTE_CHANGE_REASON_SERVICE_UNAVAILABLE);
            baseline(); endpoint[0] = fallback_endpoint; available[0] = 0;
            check("unhealthy first fallback blocks healthy duplicate", 0);
            valid[0] = 0;
            check("invalid earlier duplicate ignored", QSHELL_ROUTE_CHANGE_REASON_SERVICE_UNAVAILABLE);
        end
        if (SERVICE_SLOTS > 2) begin
            baseline(); endpoint[1] = endpoint[0]; quarantined[1] = 1;
            check("later active quarantine ignored", QSHELL_ROUTE_CHANGE_REASON_LATENCY_THRESHOLD);
            quarantined[0] = 1; quarantined[1] = 0;
            check("first active quarantine wins", QSHELL_ROUTE_CHANGE_REASON_SERVICE_QUARANTINED);
            baseline(); endpoint[1] = fallback_endpoint; generation[1] = 8;
            check("stale first fallback blocks duplicate", 0);
            generation[1] = 7; capacity[1] = 7;
            check("first fallback capacity blocks duplicate", 0);
            capacity[1] = 8; quarantined[2] = 1;
            check("healthy first fallback ignores bad duplicate", QSHELL_ROUTE_CHANGE_REASON_LATENCY_THRESHOLD);
        end
        // Small identity domain deliberately makes duplicate/missing endpoints
        // frequent. Full-width generations and capacities catch truncation.
        for (int trial = 0; trial < 50000; trial++) begin
            baseline();
            for (int slot = 0; slot < SERVICE_SLOTS; slot++) begin
                valid[slot] = $urandom_range(0, 3) != 0;
                endpoint[slot] = 100 + $urandom_range(0, SERVICE_SLOTS);
                available[slot] = $urandom_range(0, 3) != 0;
                quarantined[slot] = $urandom_range(0, 3) == 0;
                generation[slot] = $urandom_range(0, 2) == 0 ? $urandom : 7;
                configured[slot] = $urandom_range(0, 1) != 0;
                capacity[slot] = $urandom_range(0, 3) == 0 ? $urandom : $urandom_range(0, 10);
            end
            active_endpoint = 100 + $urandom_range(0, SERVICE_SLOTS);
            fallback_endpoint = 100 + $urandom_range(0, SERVICE_SLOTS);
            route_valid = $urandom_range(0, 7) != 0;
            enabled = $urandom_range(0, 7) != 0;
            fallback_valid = $urandom_range(0, 7) != 0;
            version = $urandom_range(0, 15) == 0 ? 32'hffff_ffff : 12;
            active_generation = $urandom_range(0, 7) == 0 ? $urandom : 7;
            fallback_generation = $urandom_range(0, 7) == 0 ? $urandom : 7;
            queue_limit = $urandom_range(0, 15) == 0 ? $urandom : $urandom_range(0, 10);
            health_valid = $urandom_range(0, 1) != 0;
            health_version = $urandom_range(0, 1) != 0 ? 12 : $urandom;
            health_generation = $urandom_range(0, 1) != 0 ? 7 : $urandom;
            check("random differential");
        end
        $display("PASS fallback qualification services=%0d checks=%0d none=%0d quarantine=%0d unavailable=%0d generation=%0d latency=%0d",
                 SERVICE_SLOTS, checks, reason_hits[0],
                 reason_hits[QSHELL_ROUTE_CHANGE_REASON_SERVICE_QUARANTINED],
                 reason_hits[QSHELL_ROUTE_CHANGE_REASON_SERVICE_UNAVAILABLE],
                 reason_hits[QSHELL_ROUTE_CHANGE_REASON_SERVICE_GENERATION_CHANGED],
                 reason_hits[QSHELL_ROUTE_CHANGE_REASON_LATENCY_THRESHOLD]);
        $finish;
    end
endmodule
