`timescale 1ns / 1ps

module tb;
    logic aclk = 0;
    logic aresetn = 0;
    logic configuration_safe = 0;
    logic config_valid = 0;
    logic config_ready = 0;
    logic response_valid = 0;
    logic response_ready = 0;
    logic directory_nonempty = 0;
    logic zero_valid = 0;
    logic zero_available = 0;
    logic zero_quarantined = 0;
    logic quiesced = 0;
    logic validation_active = 0;
    logic configuration_reserved = 0;
    logic scheduler_flush = 0;
    logic decoupled = 0;
    logic binding_changed = 0;
    logic configuration_pending;
    logic usable;
    logic legacy_enable;
    logic legacy_flush;
    logic scheduler_enable;
    logic scheduler_passthrough_flush;

    (* keep_hierarchy = "yes" *)
    qshell_legacy_permission_boundary dut (
        .aclk(aclk), .aresetn(aresetn),
        .configuration_safe(configuration_safe),
        .route_config_valid(config_valid), .route_config_ready(config_ready),
        .route_config_response_valid(response_valid),
        .route_config_response_ready(response_ready),
        .service_directory_nonempty(directory_nonempty),
        .service_zero_valid(zero_valid),
        .service_zero_available(zero_available),
        .service_zero_quarantined(zero_quarantined),
        .quiesced(quiesced),
        .validation_active(validation_active),
        .legacy_configuration_pending(configuration_pending),
        .configuration_reserved(configuration_reserved),
        .scheduler_flush(scheduler_flush),
        .slot_zero_decoupled(decoupled),
        .service_zero_binding_changed(binding_changed),
        .service_zero_usable(usable),
        .legacy_enable(legacy_enable),
        .legacy_flush(legacy_flush),
        .scheduler_passthrough_enable(scheduler_enable),
        .scheduler_passthrough_flush(scheduler_passthrough_flush)
    );

    task automatic tick;
        #1 aclk = 1;
        #1 aclk = 0;
        #1;
    endtask

    task automatic sweep(input logic expected_pending);
        for (int bits = 0; bits < 1024; bits++) begin
            {directory_nonempty, zero_valid, zero_available, zero_quarantined,
             quiesced, validation_active, configuration_reserved,
             scheduler_flush, decoupled, binding_changed} = bits;
            #1;
            if (configuration_pending !== expected_pending)
                $fatal(1, "pending changed during combinational sweep");
            if (usable !== (!directory_nonempty ||
                            (zero_valid && zero_available &&
                             !zero_quarantined && !quiesced)))
                $fatal(1, "service_zero_usable mismatch at vector %0d", bits);
            if (legacy_flush !== (scheduler_flush || decoupled || binding_changed))
                $fatal(1, "legacy_flush mismatch at vector %0d", bits);
            if (legacy_enable !== (!validation_active && !configuration_pending &&
                                   !configuration_reserved && usable))
                $fatal(1, "legacy_enable mismatch at vector %0d pending %0d",
                       bits, expected_pending);
            if (scheduler_enable !== (legacy_enable && !legacy_flush))
                $fatal(1, "scheduler passthrough enable mismatch at vector %0d", bits);
            if (scheduler_passthrough_flush !==
                (legacy_flush && !validation_active))
                $fatal(1, "scheduler passthrough flush mismatch at vector %0d", bits);
        end
    endtask

    initial begin
        // Keep reset asserted across a clock edge before release.
        tick();
        if (configuration_pending !== 1'b0) $fatal(1, "reset did not clear fence");
        aresetn = 1;

        // Produce pending=0 through reset, then sweep only combinational inputs.
        sweep(1'b0);

        // Accept a reserved safe configuration request to establish pending=1.
        directory_nonempty = 0;
        validation_active = 0;
        configuration_reserved = 1;
        scheduler_flush = 0;
        configuration_safe = 1;
        config_valid = 1;
        config_ready = 1;
        tick();
        if (configuration_pending !== 1'b1)
            $fatal(1, "configuration acceptance did not set fence");
        config_valid = 0;
        config_ready = 0;
        configuration_safe = 0;
        configuration_reserved = 0;
        sweep(1'b1);

        // Return state inputs to an idle transaction before clocked checks.
        scheduler_flush = 0;
        validation_active = 0;
        configuration_reserved = 0;
        configuration_safe = 0;
        // Pending holds without a response and through response backpressure.
        response_valid = 1;
        response_ready = 0;
        tick();
        if (configuration_pending !== 1'b1)
            $fatal(1, "fence failed to hold under response backpressure");
        response_ready = 1;
        tick();
        if (configuration_pending !== 1'b0)
            $fatal(1, "response handshake failed to clear fence");
        response_valid = 0;

        // Simultaneous response and new request retain response-clear priority.
        configuration_reserved = 1;
        configuration_safe = 1;
        config_valid = 1;
        config_ready = 1;
        response_valid = 1;
        tick();
        if (configuration_pending !== 1'b0)
            $fatal(1, "response clear did not retain priority");

        // With no response, an accepted request sets the fence; flush clears it.
        response_valid = 0;
        tick();
        if (configuration_pending !== 1'b1)
            $fatal(1, "request did not set fence after response");
        scheduler_flush = 1;
        tick();
        if (configuration_pending !== 1'b0)
            $fatal(1, "scheduler flush did not clear fence");
        scheduler_flush = 0;

        // Verify asynchronous-looking reset qualification at the next edge.
        aresetn = 0;
        tick();
        if (configuration_pending !== 1'b0) $fatal(1, "reset did not clear fence");
        $display("qshell_legacy_permission_boundary_tb: PASS (two 1024-vector sweeps + sequential fence checks)");
        $finish;
    end
endmodule
