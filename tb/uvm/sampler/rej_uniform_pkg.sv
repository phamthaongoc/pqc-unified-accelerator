`timescale 1ns/1ps
// ===========================================================================
// rej_uniform_pkg.sv — block-level UVM environment for rej_uniform
// (Dilithium matrix-A rejection sampler, FIPS 204 CoeffFromThreeBytes).
//
// The driver plays the SHAKE-128 squeeze source (feeds din words on din_next);
// the monitor collects (coeff_idx, coeff); the scoreboard predicts the expected
// coefficient stream with a byte-exact reference model and checks DUT == model.
// Covergroups (accept/reject, value bands, rejects-per-run) are compiled only
// when +define+PQC_FCOV is set (off by default; Vivado XSim / Verilator run the
// checker without them).
// ===========================================================================
package rej_uniform_pkg;
    import uvm_pkg::*;
    `include "uvm_macros.svh"

    localparam bit [23:0] RU_Q = 24'd8380417;   // Dilithium modulus

    // -----------------------------------------------------------------------
    // Byte-exact reference model: flatten words to little-endian bytes, take
    // consecutive 3-byte groups, clear bit 23, accept if < q.
    // -----------------------------------------------------------------------
    function automatic void rej_uniform_model(
            input  bit [31:0] words[],
            input  int        nwords,
            output bit [22:0] exp_coeff[$],
            output int         rejects,
            output bit [22:0] cand_val[$],
            output bit         cand_acc[$]);
        byte unsigned b[$];
        bit  [23:0]   cand;
        int           i;
        exp_coeff = {}; cand_val = {}; cand_acc = {}; rejects = 0;
        for (i = 0; i < nwords; i++) begin
            b.push_back(words[i][7:0]);
            b.push_back(words[i][15:8]);
            b.push_back(words[i][23:16]);
            b.push_back(words[i][31:24]);
        end
        i = 0;
        while (exp_coeff.size() < 256 && (i + 2) < b.size()) begin
            cand = ({b[i+2], b[i+1], b[i]}) & 24'h7fffff;
            i   += 3;
            cand_val.push_back(cand[22:0]);
            if (cand < RU_Q) begin
                cand_acc.push_back(1'b1);
                exp_coeff.push_back(cand[22:0]);
            end else begin
                cand_acc.push_back(1'b0);
                rejects++;
            end
        end
    endfunction

    // -----------------------------------------------------------------------
    // Transaction items
    // -----------------------------------------------------------------------
    class ru_item extends uvm_sequence_item;
        bit [31:0] words[];
        int        nwords;
        `uvm_object_utils(ru_item)
        function new(string name="ru_item"); super.new(name); endfunction
    endclass

    class ru_coeff extends uvm_sequence_item;
        bit [7:0]  idx;
        bit [22:0] val;
        `uvm_object_utils(ru_coeff)
        function new(string name="ru_coeff"); super.new(name); endfunction
    endclass

    // -----------------------------------------------------------------------
    // Driver: SHAKE source + start pulse (mirrors tb_rej_uniform feeder)
    // -----------------------------------------------------------------------
    class ru_driver extends uvm_driver#(ru_item);
        `uvm_component_utils(ru_driver)
        virtual rej_uniform_if vif;
        uvm_analysis_port#(ru_item) stim_ap;
        function new(string name, uvm_component parent); super.new(name,parent); endfunction
        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            stim_ap = new("stim_ap", this);
            if (!uvm_config_db#(virtual rej_uniform_if)::get(this,"","vif",vif))
                `uvm_fatal("VIF","rej_uniform_if missing")
        endfunction
        task run_phase(uvm_phase phase);
            ru_item req;
            wait (vif.rst_n === 1'b1);
            forever begin
                seq_item_port.get_next_item(req);
                drive(req);
                seq_item_port.item_done();
            end
        endtask
        task drive(ru_item it);
            int feed_ptr;
            stim_ap.write(it);                 // give stimulus to the scoreboard
            @(negedge vif.clk);
            vif.din = 0; vif.din_valid = 0; vif.start = 0;
            @(negedge vif.clk); vif.start = 1;
            @(negedge vif.clk); vif.start = 0;
            feed_ptr = 0;
            fork
                begin : feeder
                    forever begin
                        @(posedge vif.clk);
                        if (vif.din_next) begin
                            feed_ptr       = feed_ptr + 1;  // blocking: automatic var, XSim disallows NBA
                            vif.din_valid <= 1'b0;
                        end else if (feed_ptr < it.nwords && vif.busy) begin
                            vif.din       <= it.words[feed_ptr];
                            vif.din_valid <= 1'b1;
                        end else begin
                            vif.din_valid <= 1'b0;
                        end
                    end
                end
                begin : wait_done
                    int guard;
                    guard = 0;
                    while (vif.done !== 1'b1 && guard < 200000) begin
                        @(posedge vif.clk); guard++;
                    end
                    if (vif.done !== 1'b1) `uvm_fatal("RU_HANG","DUT never raised done")
                end
            join_any
            disable fork;
            @(negedge vif.clk);
            vif.din_valid = 0;
        endtask
    endclass

    // -----------------------------------------------------------------------
    // Monitor: collect accepted coefficients
    // -----------------------------------------------------------------------
    class ru_monitor extends uvm_component;
        `uvm_component_utils(ru_monitor)
        virtual rej_uniform_if vif;
        uvm_analysis_port#(ru_coeff) obs_ap;
        function new(string name, uvm_component parent); super.new(name,parent); endfunction
        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            obs_ap = new("obs_ap", this);
            if (!uvm_config_db#(virtual rej_uniform_if)::get(this,"","vif",vif))
                `uvm_fatal("VIF","rej_uniform_if missing")
        endfunction
        task run_phase(uvm_phase phase);
            ru_coeff c;
            forever begin
                @(posedge vif.clk);
                if (vif.coeff_valid) begin
                    c = ru_coeff::type_id::create("c");
                    c.idx = vif.coeff_idx;
                    c.val = vif.coeff;
                    obs_ap.write(c);
                end
            end
        endtask
    endclass

    class ru_agent extends uvm_agent;
        `uvm_component_utils(ru_agent)
        uvm_sequencer#(ru_item) sequencer;
        ru_driver  driver;
        ru_monitor monitor;
        function new(string name, uvm_component parent); super.new(name,parent); endfunction
        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            sequencer = uvm_sequencer#(ru_item)::type_id::create("sequencer",this);
            driver    = ru_driver::type_id::create("driver",this);
            monitor   = ru_monitor::type_id::create("monitor",this);
        endfunction
        function void connect_phase(uvm_phase phase);
            driver.seq_item_port.connect(sequencer.seq_item_export);
        endfunction
    endclass

    // -----------------------------------------------------------------------
    // Scoreboard: reference-model prediction + in-order comparison
    // -----------------------------------------------------------------------
    `uvm_analysis_imp_decl(_stim)
    `uvm_analysis_imp_decl(_obs)
    class ru_scoreboard extends uvm_component;
        `uvm_component_utils(ru_scoreboard)
        uvm_analysis_imp_stim#(ru_item,  ru_scoreboard) stim_imp;
        uvm_analysis_imp_obs #(ru_coeff, ru_scoreboard) obs_imp;
        bit [22:0] expected[$];
        int        exp_rejects;
        int        obs_cnt;
        bit        have_model;
`ifdef PQC_FCOV
        bit [22:0] cv; bit ca; int cr;
        covergroup cg_cand with function sample(bit [22:0] v, bit acc);
            option.per_instance = 1;
            accept  : coverpoint acc { bins reject = {0}; bins accept = {1}; }
            vband   : coverpoint v {
                bins low     = {[0           : 2793471]};
                bins mid     = {[2793472     : 5586943]};
                bins high    = {[5586944     : 8380416]};
                bins rejband = {[8380417     : 8388607]};
            }
            acc_x_band : cross accept, vband {
                // reject chi o rejband; accept chi o low/mid/high -> 4 to hop con lai bat kha thi
                ignore_bins imposs =
                    (binsof(accept.reject) && (binsof(vband.low) || binsof(vband.mid) || binsof(vband.high)))
                 || (binsof(accept.accept) && binsof(vband.rejband));
            }
        endgroup
        covergroup cg_run with function sample(int rej);
            option.per_instance = 1;
            nrej : coverpoint rej { bins none={0}; bins few={[1:4]};
                                    bins some={[5:50]}; bins many={[51:$]}; }
        endgroup
`endif
        function new(string name, uvm_component parent);
            super.new(name,parent);
`ifdef PQC_FCOV
            cg_cand = new();
            cg_run  = new();
`endif
        endfunction
        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            stim_imp = new("stim_imp", this);
            obs_imp  = new("obs_imp",  this);
        endfunction
        function void write_stim(ru_item it);
            bit [22:0] cvals[$];
            bit        caccs[$];
            int        i;
            rej_uniform_model(it.words, it.nwords, expected, exp_rejects, cvals, caccs);
            have_model = 1; obs_cnt = 0;
            `uvm_info("RU_SB",$sformatf("model predicts %0d coeffs, %0d rejects from %0d words",
                        expected.size(), exp_rejects, it.nwords), UVM_LOW)
`ifdef PQC_FCOV
            for (i = 0; i < cvals.size(); i++) cg_cand.sample(cvals[i], caccs[i]);
            cg_run.sample(exp_rejects);
`endif
        endfunction
        function void write_obs(ru_coeff c);
            bit [22:0] e;
            if (!have_model) begin
                `uvm_error("RU_SB","coeff before stimulus"); return;
            end
            if (obs_cnt >= expected.size()) begin
                `uvm_error("RU_EXTRA",$sformatf("coeff #%0d beyond model (%0d)",obs_cnt,expected.size()));
                return;
            end
            e = expected[obs_cnt];
            if (c.val !== e)
                `uvm_error("RU_MISMATCH",$sformatf("coeff[%0d]: got=%0d exp=%0d",obs_cnt,c.val,e));
            if (c.idx !== obs_cnt[7:0])
                `uvm_error("RU_IDX",$sformatf("coeff[%0d]: idx=%0d expected=%0d",obs_cnt,c.idx,obs_cnt[7:0]));
            obs_cnt++;
        endfunction
        function void report_phase(uvm_phase phase);
            if (!have_model) begin
                `uvm_error("RU_SB","no stimulus seen")
            end else if (obs_cnt != 256) begin
                `uvm_error("RU_COUNT",$sformatf("collected %0d coeffs, expected 256",obs_cnt))
            end else begin
                `uvm_info("RU_SB","PASS: 256 coefficients match reference model",UVM_LOW)
            end
        endfunction
    endclass

    class ru_env extends uvm_env;
        `uvm_component_utils(ru_env)
        ru_agent      agent;
        ru_scoreboard sb;
        function new(string name, uvm_component parent); super.new(name,parent); endfunction
        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            agent = ru_agent::type_id::create("agent",this);
            sb    = ru_scoreboard::type_id::create("sb",this);
        endfunction
        function void connect_phase(uvm_phase phase);
            agent.driver.stim_ap.connect(sb.stim_imp);
            agent.monitor.obs_ap.connect(sb.obs_imp);
        endfunction
    endclass

    // -----------------------------------------------------------------------
    // Sequences
    // -----------------------------------------------------------------------
    class ru_random_seq extends uvm_sequence#(ru_item);
        `uvm_object_utils(ru_random_seq)
        int n = 320;
        function new(string name="ru_random_seq"); super.new(name); endfunction
        task body();
            ru_item it = ru_item::type_id::create("it");
            start_item(it);
            it.nwords = n;
            it.words  = new[n];
            foreach (it.words[i]) it.words[i] = $urandom;
            finish_item(it);
        endtask
    endclass

    // Forces candidates into the reject band every `period` to exercise rejects.
    class ru_reject_seq extends uvm_sequence#(ru_item);
        `uvm_object_utils(ru_reject_seq)
        int ncand = 300;
        int period = 25;
        function new(string name="ru_reject_seq"); super.new(name); endfunction
        task body();
            ru_item it = ru_item::type_id::create("it");
            byte unsigned b[$];
            bit [23:0] v;
            int k, nw;
            for (k = 0; k < ncand; k++) begin
                if (k % period == 0) v = 24'h7fffff;                 // >= q -> reject
                else                 v = (k * 32'd131071) % RU_Q;    // < q  -> accept
                b.push_back(v[7:0]); b.push_back(v[15:8]); b.push_back(v[23:16]);
            end
            while (b.size() % 4 != 0) b.push_back(8'h00);
            nw = b.size()/4;
            start_item(it);
            it.nwords = nw;
            it.words  = new[nw];
            foreach (it.words[i]) it.words[i] = {b[i*4+3], b[i*4+2], b[i*4+1], b[i*4]};
            finish_item(it);
        endtask
    endclass

    // Tao >50 reject de hit bin nrej "many" (period nho)
    class ru_rejheavy_seq extends uvm_sequence#(ru_item);
        `uvm_object_utils(ru_rejheavy_seq)
        int ncand = 420;
        int period = 4;
        function new(string name="ru_rejheavy_seq"); super.new(name); endfunction
        task body();
            ru_item it = ru_item::type_id::create("it");
            byte unsigned b[$];
            bit [23:0] v;
            int k, nw;
            for (k = 0; k < ncand; k++) begin
                if (k % period == 0) v = 24'h7fffff;
                else                 v = (k * 32'd131071) % RU_Q;
                b.push_back(v[7:0]); b.push_back(v[15:8]); b.push_back(v[23:16]);
            end
            while (b.size() % 4 != 0) b.push_back(8'h00);
            nw = b.size()/4;
            start_item(it);
            it.nwords = nw;
            it.words  = new[nw];
            foreach (it.words[i]) it.words[i] = {b[i*4+3], b[i*4+2], b[i*4+1], b[i*4]};
            finish_item(it);
        endtask
    endclass

    // Replays the existing directed golden vector (known-good self-check).
    class ru_file_seq extends uvm_sequence#(ru_item);
        `uvm_object_utils(ru_file_seq)
        function new(string name="ru_file_seq"); super.new(name); endfunction
        task body();
            ru_item it = ru_item::type_id::create("it");
            bit [31:0] mem[0:1023];
            string path;
            int len, i;
            foreach (mem[j]) mem[j] = 32'hxxxxxxxx;
            if (!$value$plusargs("RU_VEC=%s",path))
                path = "tb/sample/vectors/rej_uniform_input.hex";
            $readmemh(path, mem);
            len = 0;
            for (i = 0; i < 1024; i++) if (mem[i] !== 32'hxxxxxxxx) len = i + 1;
            if (len == 0) `uvm_fatal("RU_VEC",$sformatf("empty/missing vector %s",path))
            start_item(it);
            it.nwords = len;
            it.words  = new[len];
            for (i = 0; i < len; i++) it.words[i] = mem[i];
            finish_item(it);
        endtask
    endclass

    // -----------------------------------------------------------------------
    // Test: pick a sequence with +RU_SEQ=rand|reject|file (default rand)
    // -----------------------------------------------------------------------
    class ru_test extends uvm_test;
        `uvm_component_utils(ru_test)
        ru_env env;
        function new(string name, uvm_component parent); super.new(name,parent); endfunction
        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env = ru_env::type_id::create("env",this);
        endfunction
        task run_phase(uvm_phase phase);
            string mode;
            ru_random_seq rseq;
            ru_reject_seq xseq;
            ru_file_seq   fseq;
            ru_rejheavy_seq hseq;
            if (!$value$plusargs("RU_SEQ=%s",mode)) mode = "rand";
            phase.raise_objection(this);
            case (mode)
                "reject": begin xseq=ru_reject_seq::type_id::create("xseq"); xseq.start(env.agent.sequencer); end
                "rejheavy": begin hseq=ru_rejheavy_seq::type_id::create("hseq"); hseq.start(env.agent.sequencer); end
                "file":   begin fseq=ru_file_seq::type_id::create("fseq");   fseq.start(env.agent.sequencer); end
                default:  begin rseq=ru_random_seq::type_id::create("rseq"); rseq.start(env.agent.sequencer); end
            endcase
            #200ns;
            phase.drop_objection(this);
        endtask
    endclass
endpackage
