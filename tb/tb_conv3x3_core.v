// ============================================================================
// tb_conv3x3_core.v  --  Self-checking testbench (Verilog-2001)
//
// Model referensi perilaku (golden) dihitung di dalam testbench dengan
// aritmetika integer, lalu dibandingkan otomatis dengan keluaran DUT.
// Selain nilai result, testbench juga memeriksa protokol:
//   * latensi start -> done tetap (LATENCY siklus)
//   * done berupa pulsa tepat 1 siklus, busy tinggi selama operasi
//   * start saat busy diabaikan, reset sinkron di tengah operasi
// Akhir simulasi mencetak "ALL TESTS PASSED" atau "TEST FAILED".
// ============================================================================
module tb_conv3x3_core;

    localparam integer LATENCY = 12;   // siklus dari tepi start s/d done=1
    localparam integer N_RAND  = 2000;

    reg               clk = 1'b0;
    reg               rst_n = 1'b0;
    reg               start = 1'b0;
    reg        [71:0] pixels  = 72'd0;
    reg        [71:0] weights = 72'd0;
    reg signed [15:0] bias    = 16'sd0;
    reg        [4:0]  shamt   = 5'd0;
    wire              busy, done;
    wire       [7:0]  result;

    integer n_test = 0, n_fail = 0, seed = 2026, i;

    conv3x3_core dut (
        .clk(clk), .rst_n(rst_n), .start(start),
        .pixels(pixels), .weights(weights), .bias(bias), .shamt(shamt),
        .busy(busy), .done(done), .result(result)
    );

    always #5 clk = ~clk;   // 100 MHz di simulasi

    // ---------------- golden model ----------------
    function [7:0] golden;
        input [71:0] px, wt;
        input signed [15:0] b;
        input [4:0] sh;
        integer k, acc, p, w;
        begin
            acc = b;
            for (k = 0; k < 9; k = k + 1) begin
                p = px[8*k +: 8];                       // 0..255
                w = wt[8*k +: 8];
                if (w > 127) w = w - 256;               // int8
                acc = acc + p * w;
            end
            if (acc < 0)               golden = 8'd0;   // ReLU
            else if ((acc >>> sh) > 255) golden = 8'd255;
            else                       golden = acc >>> sh;
        end
    endfunction

    // ---------------- satu operasi + pemeriksaan ----------------
    task run_op;
        input [71:0] px, wt;
        input signed [15:0] b;
        input [4:0] sh;
        input [8*24-1:0] name;
        reg   [7:0] exp_v;
        integer cyc;
        begin
            @(negedge clk);
            pixels = px; weights = wt; bias = b; shamt = sh;
            start  = 1'b1;
            exp_v  = golden(px, wt, b, sh);
            @(negedge clk);
            start  = 1'b0;
            cyc = 1;
            if (!busy) begin
                n_fail = n_fail + 1;
                $display("FAIL [%0s] busy tidak naik setelah start", name);
            end
            while (!done && cyc < 50) begin
                @(negedge clk);
                cyc = cyc + 1;
                if (!done && !busy) begin
                    n_fail = n_fail + 1;
                    $display("FAIL [%0s] busy turun sebelum done", name);
                end
            end
            n_test = n_test + 1;
            if (!done) begin
                n_fail = n_fail + 1;
                $display("FAIL [%0s] timeout, done tidak pernah naik", name);
            end else if (cyc != LATENCY) begin
                n_fail = n_fail + 1;
                $display("FAIL [%0s] latensi %0d, harusnya %0d", name, cyc, LATENCY);
            end else if (result !== exp_v) begin
                n_fail = n_fail + 1;
                $display("FAIL [%0s] result=%0d expected=%0d", name, result, exp_v);
            end else if (n_test <= 24) begin
                $display("PASS [%0s] result=%0d", name, result);
            end
            @(negedge clk);   // done harus pulsa 1 siklus
            if (done || busy) begin
                n_fail = n_fail + 1;
                $display("FAIL [%0s] done/busy tidak kembali ke 0", name);
            end
        end
    endtask

    function [71:0] fill;            // 9 byte bernilai sama
        input [7:0] v;
        fill = {9{v}};
    endfunction

    // kernel dari kernel_rom sistem utama
    localparam [71:0] K_SOBEL_X = 72'h0100ff0200fe0100ff;
    localparam [71:0] K_SOBEL_Y = 72'h010201000000fffeff;
    localparam [71:0] K_SHARPEN = 72'h00ff00ff05ff00ff00;
    localparam [71:0] K_BLUR    = 72'h010201020402010201;
    localparam [71:0] P_RAMP    = 72'h5a50463c32281e140a;   // 10,20,...,90
    localparam [71:0] P_EDGE    = 72'hff0000ff0000ff0000;   // kolom kiri terang

    reg [7:0] r_hold;
    integer   seen_done;

    initial begin
        $dumpfile("tb_conv3x3_core.vcd");
        $dumpvars(0, tb_conv3x3_core);

        // ---- reset ----
        repeat (3) @(negedge clk);
        n_test = n_test + 1;
        if (busy || done || result !== 8'd0) begin
            n_fail = n_fail + 1; $display("FAIL [reset] keluaran tidak nol saat reset");
        end else $display("PASS [reset] busy=0 done=0 result=0");
        rst_n = 1'b1;

        // ---- operasi dasar: 4 kernel sistem utama ----
        run_op(P_RAMP, K_SOBEL_X, 16'sd0, 5'd0, "sobel_x ramp");
        run_op(P_RAMP, K_SOBEL_Y, 16'sd0, 5'd0, "sobel_y ramp");
        run_op(P_RAMP, K_SHARPEN, 16'sd0, 5'd0, "sharpen ramp");
        run_op(P_RAMP, K_BLUR,    16'sd0, 5'd4, "blur ramp");
        run_op(P_EDGE, K_SOBEL_X, 16'sd0, 5'd0, "sobel_x edge (sat)");
        run_op(P_EDGE, K_BLUR,    16'sd0, 5'd4, "blur edge");

        // ---- kondisi batas ----
        run_op(fill(8'h00), fill(8'h7f), 16'sd0,      5'd0,  "semua piksel 0");
        run_op(fill(8'hff), fill(8'h00), 16'sd0,      5'd0,  "semua bobot 0");
        run_op(fill(8'hff), fill(8'h7f), 16'sd32767,  5'd0,  "maks positif (sat)");
        run_op(fill(8'hff), fill(8'h7f), 16'sd32767,  5'd31, "maks, shamt=31");
        run_op(fill(8'hff), fill(8'h80), -16'sd32768, 5'd0,  "maks negatif (ReLU)");
        run_op(fill(8'hff), fill(8'h80), 16'sd0,      5'd31, "negatif, shamt=31");
        run_op(fill(8'h00), fill(8'h00), 16'sd255,    5'd0,  "bias=255 tepat");
        run_op(fill(8'h00), fill(8'h00), 16'sd256,    5'd0,  "bias=256 -> sat");
        run_op(fill(8'h00), fill(8'h00), -16'sd1,     5'd0,  "bias=-1 -> ReLU");
        run_op(fill(8'h00), fill(8'h00), 16'sd511,    5'd1,  "511>>1 = 255");
        run_op(fill(8'h00), fill(8'h00), 16'sd512,    5'd1,  "512>>1 -> sat");
        run_op(72'hff, 72'h01, 16'sd0, 5'd0, "hanya elemen 0");
        run_op({8'hff,64'd0}, {8'h01,64'd0}, 16'sd0, 5'd0, "hanya elemen 8");
        run_op(fill(8'h01), fill(8'h01), 16'sd0, 5'd0, "jumlah 9");

        // ---- start saat busy harus diabaikan ----
        @(negedge clk);
        pixels = P_RAMP; weights = K_BLUR; bias = 0; shamt = 4; start = 1'b1;
        @(negedge clk);
        seen_done = 0;
        for (i = 0; i < 30; i = i + 1) begin   // start ditahan tinggi
            if (done) seen_done = seen_done + 1;
            @(negedge clk);
        end
        start = 1'b0;
        n_test = n_test + 1;
        // start terus-menerus: operasi berulang back-to-back, masing-masing 13 siklus
        if (seen_done < 2) begin
            n_fail = n_fail + 1; $display("FAIL [start ditahan] done hanya %0d kali", seen_done);
        end else $display("PASS [start ditahan] %0d operasi back-to-back, tidak macet", seen_done);
        repeat (15) @(negedge clk);

        // ---- reset sinkron di tengah operasi ----
        @(negedge clk);
        pixels = fill(8'hff); weights = fill(8'h7f); bias = 0; shamt = 0; start = 1'b1;
        @(negedge clk); start = 1'b0;
        repeat (4) @(negedge clk);
        rst_n = 1'b0;
        @(negedge clk);
        n_test = n_test + 1;
        if (busy || done || result !== 8'd0) begin
            n_fail = n_fail + 1; $display("FAIL [reset tengah] DUT tidak kembali IDLE");
        end else $display("PASS [reset tengah] DUT kembali IDLE");
        rst_n = 1'b1;
        run_op(P_RAMP, K_SHARPEN, 16'sd0, 5'd0, "setelah reset");

        // ---- result bertahan setelah done ----
        r_hold = result;
        repeat (5) @(negedge clk);
        n_test = n_test + 1;
        if (result !== r_hold) begin
            n_fail = n_fail + 1; $display("FAIL [hold] result berubah saat IDLE");
        end else $display("PASS [hold] result stabil saat IDLE");

        // ---- uji acak ----
        for (i = 0; i < N_RAND; i = i + 1)
            run_op({$random(seed), $random(seed), $random(seed)},
                   {$random(seed), $random(seed), $random(seed)},
                   $random(seed), $random(seed), "acak");
        $display("PASS [acak] %0d vektor acak dijalankan", N_RAND);

        // ---- ringkasan ----
        $display("--------------------------------------------");
        $display("Total pemeriksaan: %0d, gagal: %0d", n_test, n_fail);
        if (n_fail == 0) $display("ALL TESTS PASSED");
        else             $display("TEST FAILED");
        $finish(0);
    end

endmodule
