`timescale 1ns/1ps
// ===========================================================================
// ntt_pkg.sv — block-level UVM environment for ntt_core (Kyber/Dilithium NTT).
//
// Driver plays the external RAM port (load mem_a[/mem_b], pulse start, wait
// done, read mem_a back). Two check styles:
//   - GOLDEN: forward NTT vs vectors/tb/ntt_*_{in,out}.hex (absolute, both modes)
//   - ROUND-TRIP: random P -> NTT -> INTT -> R; check R = c*P (mod q) for one
//     constant c, via cross-multiply R[i]*P[k] == R[k]*P[i] (no Montgomery
//     constant and no reference model needed).
// Covergroups guarded by +define+PQC_FCOV (off by default; XSim/Verilator run
// the checks unchanged).
// ===========================================================================
package ntt_pkg;
    import uvm_pkg::*;
    `include "uvm_macros.svh"

    localparam longint KQ = 3329;
    localparam longint DQ = 8380417;

    function automatic longint qmod(input longint x, input longint q);
        longint r;
        r = x % q;
        if (r < 0) r = r + q;
        return r;
    endfunction

    // -----------------------------------------------------------------------
    // One polynomial operation
    // -----------------------------------------------------------------------
    class ntt_item extends uvm_sequence_item;
        bit               mode;          // 0=Kyber, 1=Dilithium
        bit [1:0]         op;            // 00=NTT, 01=INTT
        bit signed [31:0] a[256];        // input poly (mem_a)
        bit signed [31:0] b[256];        // input poly (mem_b, for PMUL)
        bit signed [31:0] result[256];   // filled by driver after read-back
        int               check_kind;    // 0=raw(no check), 1=golden
        bit signed [31:0] golden[256];
        string            label;
        `uvm_object_utils(ntt_item)
        function new(string name="ntt_item"); super.new(name); endfunction
    endclass

    // -----------------------------------------------------------------------
    // Driver: external RAM port of ntt_core
    // -----------------------------------------------------------------------
    class ntt_driver extends uvm_driver#(ntt_item);
        `uvm_component_utils(ntt_driver)
        virtual ntt_if vif;
        uvm_analysis_port#(ntt_item) ap;
        function new(string name, uvm_component parent); super.new(name,parent); endfunction
        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            ap = new("ap", this);
            if (!uvm_config_db#(virtual ntt_if)::get(this,"","vif",vif))
                `uvm_fatal("VIF","ntt_if missing")
        endfunction
        task run_phase(uvm_phase phase);
            ntt_item req;
            wait (vif.rst_n === 1'b1);
            forever begin
                seq_item_port.get_next_item(req);
                drive(req);
                seq_item_port.item_done();
            end
        endtask
        task drive(ntt_item it);
            int i, guard;
            @(negedge vif.clk);
            vif.mode <= it.mode;
            // load mem_a
            for (i=0;i<256;i++) begin
                vif.ext_we<=1'b1; vif.ext_sel<=1'b0; vif.ext_addr<=i[7:0]; vif.ext_wdata<=it.a[i];
                @(negedge vif.clk);
            end
            // load mem_b only for PMUL
            if (it.op==2'b10) begin
                for (i=0;i<256;i++) begin
                    vif.ext_we<=1'b1; vif.ext_sel<=1'b1; vif.ext_addr<=i[7:0]; vif.ext_wdata<=it.b[i];
                    @(negedge vif.clk);
                end
            end
            vif.ext_we<=1'b0; vif.ext_sel<=1'b0;
            // run
            vif.op<=it.op; vif.start<=1'b1; @(negedge vif.clk); vif.start<=1'b0;
            // wait done
            guard=0;
            while (vif.done!==1'b1 && guard<4000000) begin @(posedge vif.clk); guard++; end
            if (vif.done!==1'b1) `uvm_fatal("NTT_HANG",$sformatf("%s: done never asserted",it.label))
            @(negedge vif.clk);
            // read mem_a back
            for (i=0;i<256;i++) begin
                vif.ext_sel<=1'b0; vif.ext_addr<=i[7:0];
                @(negedge vif.clk);
                it.result[i] = vif.ext_rdata;
            end
            ap.write(it);
        endtask
    endclass

    class ntt_agent extends uvm_agent;
        `uvm_component_utils(ntt_agent)
        uvm_sequencer#(ntt_item) sequencer;
        ntt_driver driver;
        function new(string name, uvm_component parent); super.new(name,parent); endfunction
        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            sequencer = uvm_sequencer#(ntt_item)::type_id::create("sequencer",this);
            driver    = ntt_driver::type_id::create("driver",this);
        endfunction
        function void connect_phase(uvm_phase phase);
            driver.seq_item_port.connect(sequencer.seq_item_export);
        endfunction
    endclass

    // -----------------------------------------------------------------------
    // Scoreboard: GOLDEN check (forward NTT vs vectors)
    // -----------------------------------------------------------------------
    class ntt_scoreboard extends uvm_component;
        `uvm_component_utils(ntt_scoreboard)
        uvm_analysis_imp#(ntt_item, ntt_scoreboard) imp;
        int checked, errors, golden_runs;
`ifdef PQC_FCOV
        bit  s_mode; bit [1:0] s_op;
        covergroup cg_run with function sample(bit m, bit [1:0] o);
            option.per_instance = 1;
            mode : coverpoint m   { bins kyber={0}; bins dilithium={1}; }
            op   : coverpoint o   { bins ntt={0}; bins intt={1}; }  // env chi kiem NTT+INTT
            mode_x_op : cross mode, op;
        endgroup
`endif
        function new(string name, uvm_component parent);
            super.new(name,parent);
`ifdef PQC_FCOV
            cg_run = new();
`endif
        endfunction
        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            imp = new("imp", this);
        endfunction
        function void write(ntt_item it);
            longint q, g, e;
            int i, verr;
`ifdef PQC_FCOV
            cg_run.sample(it.mode, it.op);
`endif
            if (it.check_kind != 1) return;     // raw op (round-trip handled in seq)
            q = it.mode ? DQ : KQ;
            verr = 0;
            for (i=0;i<256;i++) begin
                g = qmod(it.result[i], q);
                e = qmod(it.golden[i], q);
                checked++;
                if (g != e) begin
                    errors++; verr++;
                    if (errors <= 8)
                        `uvm_error("NTT_GOLD",$sformatf("%s coeff[%0d] got=%0d exp=%0d",it.label,i,g,e))
                end
            end
            golden_runs++;
            if (verr==0) `uvm_info("NTT_SB",$sformatf("%s: 256 coeffs match golden",it.label),UVM_LOW)
        endfunction
        function void report_phase(uvm_phase phase);
            if (golden_runs==0)
                `uvm_info("NTT_SB","no golden runs (round-trip only)",UVM_LOW)
            else if (errors==0)
                `uvm_info("NTT_SB",$sformatf("GOLDEN PASS: %0d coeffs over %0d runs",checked,golden_runs),UVM_LOW)
            else
                `uvm_error("NTT_SB",$sformatf("GOLDEN FAIL: %0d mismatches / %0d",errors,checked))
        endfunction
    endclass

    class ntt_env extends uvm_env;
        `uvm_component_utils(ntt_env)
        ntt_agent      agent;
        ntt_scoreboard sb;
        function new(string name, uvm_component parent); super.new(name,parent); endfunction
        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            agent = ntt_agent::type_id::create("agent",this);
            sb    = ntt_scoreboard::type_id::create("sb",this);
        endfunction
        function void connect_phase(uvm_phase phase);
            agent.driver.ap.connect(sb.imp);
        endfunction
    endclass

    // -----------------------------------------------------------------------
    // GOLDEN sequence: forward NTT vs vectors (both modes, 4 vectors each)
    // -----------------------------------------------------------------------
    class ntt_golden_seq extends uvm_sequence#(ntt_item);
        `uvm_object_utils(ntt_golden_seq)
        function new(string name="ntt_golden_seq"); super.new(name); endfunction
        task body();
            do_mode(1'b0, "ntt_kyber_in.hex",     "ntt_kyber_out.hex",     "Kyber");
            do_mode(1'b1, "ntt_dilithium_in.hex", "ntt_dilithium_out.hex", "Dilithium");
        endtask
        task do_mode(bit m, string fin, string fout, string tag);
            bit signed [31:0] vin[1024];
            bit signed [31:0] vout[1024];
            ntt_item it;
            int v, i;
            foreach (vin[k])  vin[k]  = 'x;
            foreach (vout[k]) vout[k] = 'x;
            $readmemh(fin,  vin);
            $readmemh(fout, vout);
            for (v=0; v<4; v++) begin
                it = ntt_item::type_id::create("gold");
                start_item(it);
                it.mode=m; it.op=2'b00; it.check_kind=1;
                it.label=$sformatf("NTT-%s-vec%0d",tag,v);
                for (i=0;i<256;i++) begin
                    it.a[i]      = vin[v*256+i];
                    it.golden[i] = vout[v*256+i];
                end
                finish_item(it);
            end
        endtask
    endclass

    // -----------------------------------------------------------------------
    // ROUND-TRIP sequence: random P -> NTT -> INTT -> R; check R = c*P (mod q)
    // -----------------------------------------------------------------------
    class ntt_roundtrip_seq extends uvm_sequence#(ntt_item);
        `uvm_object_utils(ntt_roundtrip_seq)
        int iters = 3;
        function new(string name="ntt_roundtrip_seq"); super.new(name); endfunction
        task body();
            int r;
            for (r=0;r<iters;r++) do_rt(1'b0);
            for (r=0;r<iters;r++) do_rt(1'b1);
        endtask
        task do_rt(bit m);
            ntt_item it1, it2;
            bit signed [31:0] P[256], N[256], R[256];
            longint q, lhs, rhs;
            int i, idx, bad;
            q = m ? DQ : KQ;
            for (i=0;i<256;i++) P[i] = ($urandom % q);
            // NTT
            it1 = ntt_item::type_id::create("rt_ntt");
            start_item(it1);
            it1.mode=m; it1.op=2'b00; it1.check_kind=0; it1.label="RT-NTT";
            for (i=0;i<256;i++) it1.a[i]=P[i];
            finish_item(it1);
            for (i=0;i<256;i++) N[i]=it1.result[i];
            // INTT on the NTT output
            it2 = ntt_item::type_id::create("rt_intt");
            start_item(it2);
            it2.mode=m; it2.op=2'b01; it2.check_kind=0; it2.label="RT-INTT";
            for (i=0;i<256;i++) it2.a[i]=N[i];
            finish_item(it2);
            for (i=0;i<256;i++) R[i]=it2.result[i];
            // scalar-consistency: R[i]*P[idx] == R[idx]*P[i] (mod q)
            idx = -1;
            for (i=0;i<256;i++) if (qmod(P[i],q)!=0) begin idx=i; break; end
            if (idx<0) return;   // degenerate all-zero input
            if (qmod(R[idx],q)==0)
                `uvm_error("NTT_RT",$sformatf("mode=%0d round-trip R[%0d]=0 while P[%0d]!=0 (INTT likely broken)",m,idx,idx))
            bad = 0;
            for (i=0;i<256;i++) begin
                lhs = qmod( qmod(R[i],q)   * qmod(P[idx],q), q );
                rhs = qmod( qmod(R[idx],q) * qmod(P[i],q),   q );
                if (lhs != rhs) begin
                    bad++;
                    if (bad<=5) `uvm_error("NTT_RT",$sformatf("mode=%0d i=%0d not scalar-consistent (R[i]=%0d P[i]=%0d)",m,i,qmod(R[i],q),qmod(P[i],q)))
                end
            end
            if (bad==0)
                `uvm_info("NTT_RT",$sformatf("mode=%0d round-trip NTT->INTT = c*P (consistent); sample P[%0d]=%0d R[%0d]=%0d",
                           m, idx, qmod(P[idx],q), idx, qmod(R[idx],q)), UVM_LOW)
        endtask
    endclass

    // -----------------------------------------------------------------------
    // Test: +NTT_SEQ=golden|roundtrip|all (default all)
    // -----------------------------------------------------------------------
    class ntt_test extends uvm_test;
        `uvm_component_utils(ntt_test)
        ntt_env env;
        function new(string name, uvm_component parent); super.new(name,parent); endfunction
        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env = ntt_env::type_id::create("env",this);
        endfunction
        task run_phase(uvm_phase phase);
            string mode;
            ntt_golden_seq    gseq;
            ntt_roundtrip_seq rseq;
            if (!$value$plusargs("NTT_SEQ=%s",mode)) mode="all";
            phase.raise_objection(this);
            if (mode=="golden" || mode=="all") begin
                gseq = ntt_golden_seq::type_id::create("gseq");
                gseq.start(env.agent.sequencer);
            end
            if (mode=="roundtrip" || mode=="all") begin
                rseq = ntt_roundtrip_seq::type_id::create("rseq");
                rseq.start(env.agent.sequencer);
            end
            #200ns;
            phase.drop_objection(this);
        endtask
    endclass
endpackage
