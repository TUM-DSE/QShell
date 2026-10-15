`timescale 1ns / 1ps

module tb;
    logic directory_nonempty;
    logic zero_valid;
    logic zero_available;
    logic zero_quarantined;
    logic quiesced;
    logic validation_active;
    logic configuration_pending;
    logic configuration_reserved;
    logic scheduler_flush;
    logic decoupled;
    logic binding_changed;
    logic usable;
    logic legacy_enable;
    logic legacy_flush;
    logic scheduler_enable;
    logic scheduler_passthrough_flush;

    (* keep_hierarchy = "yes" *)
    qshell_legacy_permission_boundary dut (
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

    initial begin
        for (int bits = 0; bits < 2048; bits++) begin
            {directory_nonempty, zero_valid, zero_available, zero_quarantined,
             quiesced, validation_active, configuration_pending,
             configuration_reserved, scheduler_flush, decoupled, binding_changed} = bits;
            #1;
            if (usable !== (!directory_nonempty ||
                            (zero_valid && zero_available &&
                             !zero_quarantined && !quiesced)))
                $fatal(1, "service_zero_usable mismatch at vector %0d", bits);
            if (legacy_flush !== (scheduler_flush || decoupled || binding_changed))
                $fatal(1, "legacy_flush mismatch at vector %0d", bits);
            if (legacy_enable !== (!validation_active && !configuration_pending &&
                                   !configuration_reserved && usable))
                $fatal(1, "legacy_enable mismatch at vector %0d", bits);
            if (scheduler_enable !== (legacy_enable && !legacy_flush))
                $fatal(1, "scheduler passthrough enable mismatch at vector %0d", bits);
            if (scheduler_passthrough_flush !==
                (legacy_flush && !validation_active))
                $fatal(1, "scheduler passthrough flush mismatch at vector %0d", bits);
        end
        $display("qshell_legacy_permission_boundary_tb: PASS (2048 vectors)");
        $finish;
    end
endmodule
