package pqc_uvm_pkg;
    import uvm_pkg::*;
    `include "uvm_macros.svh"

`ifdef PQC_FCOV
`uvm_analysis_imp_decl(_rd)
`uvm_analysis_imp_decl(_wr)
`endif

    localparam bit [7:0] CTRL=8'h00, STATUS=8'h04, SEED_ADDR=8'h08,
                         SEED_DATA=8'h0c, MEM_ADDR=8'h10, MEM_WDATA=8'h14,
                         MEM_RDATA=8'h18, CTILDE_ADDR=8'h1c, CTILDE_DATA=8'h20;

    class axi_item extends uvm_sequence_item;
        bit is_write;
        bit [7:0] addr;
        bit [31:0] data;
        bit [3:0] strb = 4'hf;
        bit [31:0] rdata;
        bit [1:0] resp;
        `uvm_object_utils(axi_item)
        function new(string name="axi_item"); super.new(name); endfunction
    endclass

    class axi_driver extends uvm_driver#(axi_item);
        `uvm_component_utils(axi_driver)
        virtual pqc_axi_if vif;
        function new(string name, uvm_component parent); super.new(name,parent); endfunction
        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual pqc_axi_if)::get(this,"","vif",vif))
                `uvm_fatal("VIF", "AXI interface missing")
        endfunction
        task run_phase(uvm_phase phase);
            axi_item tr;
            wait (vif.resetn === 1'b1);
            forever begin
                seq_item_port.get_next_item(tr);
                if (tr.is_write) write_bus(tr);
                else read_bus(tr);
                seq_item_port.item_done();
            end
        endtask
        task write_bus(axi_item tr);
            bit aw_done, w_done;
            int cycles;
            @(negedge vif.clk);
            vif.awaddr = tr.addr; vif.awvalid = 1;
            vif.wdata = tr.data; vif.wstrb = tr.strb; vif.wvalid = 1;
            aw_done=0; w_done=0; cycles=0;
            while (!(aw_done && w_done)) begin
                @(posedge vif.clk);
                if (vif.awvalid && vif.awready) aw_done=1;
                if (vif.wvalid && vif.wready) w_done=1;
                @(negedge vif.clk);
                if (aw_done) vif.awvalid=0;
                if (w_done) vif.wvalid=0;
                if (++cycles > 1000) `uvm_fatal("AXI_TIMEOUT", "AW/W handshake timeout")
            end
            vif.bready=1;
            cycles=0;
            do begin
                @(posedge vif.clk);
                if (++cycles > 1000) `uvm_fatal("AXI_TIMEOUT", "B response timeout")
            end while (!vif.bvalid);
            tr.resp=vif.bresp;
            @(negedge vif.clk);
            vif.bready=0;
            if (tr.resp != 0) `uvm_error("AXI_BRESP", $sformatf("addr=%02h resp=%d",tr.addr,tr.resp))
        endtask
        task read_bus(axi_item tr);
            int cycles;
            @(negedge vif.clk);
            vif.araddr=tr.addr; vif.arvalid=1;
            cycles=0;
            do begin
                @(posedge vif.clk);
                if (++cycles > 1000) `uvm_fatal("AXI_TIMEOUT", "AR handshake timeout")
            end while (!vif.arready);
            @(negedge vif.clk);
            vif.arvalid=0; vif.rready=1;
            cycles=0;
            do begin
                @(posedge vif.clk);
                if (++cycles > 1000) `uvm_fatal("AXI_TIMEOUT", "R response timeout")
            end while (!vif.rvalid);
            tr.rdata=vif.rdata; tr.resp=vif.rresp;
            @(negedge vif.clk);
            vif.rready=0;
            if (tr.resp != 0) `uvm_error("AXI_RRESP", $sformatf("addr=%02h resp=%d",tr.addr,tr.resp))
        endtask
    endclass

    // Reports only completed bus responses. An AR handshake is remembered until R.
    class axi_monitor extends uvm_component;
        `uvm_component_utils(axi_monitor)
        virtual pqc_axi_if vif;
        uvm_analysis_port#(axi_item) observed;
        uvm_analysis_port#(axi_item) observed_wr;
        bit [7:0] pending_read_addr;
        bit pending_read;
        bit [7:0] pending_wr_addr;
        bit [31:0] pending_wr_data;
        function new(string name, uvm_component parent); super.new(name,parent); endfunction
        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            observed=new("observed",this);
            observed_wr=new("observed_wr",this);
            if (!uvm_config_db#(virtual pqc_axi_if)::get(this,"","vif",vif))
                `uvm_fatal("VIF", "AXI interface missing")
        endfunction
        task run_phase(uvm_phase phase);
            axi_item tr;
            forever begin
                @(posedge vif.clk);
                if (!vif.resetn) pending_read=0;
                else begin
                    if (vif.awvalid && vif.awready) begin
                        pending_wr_addr=vif.awaddr;
                    end
                    if (vif.wvalid && vif.wready) begin
                        pending_wr_data=vif.wdata;
                    end
                    if (vif.bvalid && vif.bready) begin
                        axi_item wtr;
                        wtr=axi_item::type_id::create("write_observed");
                        wtr.is_write=1; wtr.addr=pending_wr_addr;
                        wtr.data=pending_wr_data; wtr.resp=vif.bresp;
                        observed_wr.write(wtr);
                    end
                    if (vif.arvalid && vif.arready) begin
                        pending_read_addr=vif.araddr;
                        pending_read=1;
                    end
                    if (vif.rvalid && vif.rready) begin
                        if (!pending_read) `uvm_error("AXI_MON", "R response without AR")
                        tr=axi_item::type_id::create("read_observed");
                        tr.is_write=0; tr.addr=pending_read_addr;
                        tr.rdata=vif.rdata; tr.resp=vif.rresp;
                        observed.write(tr);
                        pending_read=0;
                    end
                end
            end
        endtask
    endclass

    class axi_agent extends uvm_agent;
        `uvm_component_utils(axi_agent)
        uvm_sequencer#(axi_item) sequencer;
        axi_driver driver;
        axi_monitor monitor;
        function new(string name, uvm_component parent); super.new(name,parent); endfunction
        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            sequencer=uvm_sequencer#(axi_item)::type_id::create("sequencer",this);
            driver=axi_driver::type_id::create("driver",this);
            monitor=axi_monitor::type_id::create("monitor",this);
        endfunction
        function void connect_phase(uvm_phase phase);
            driver.seq_item_port.connect(sequencer.seq_item_export);
        endfunction
    endclass

    class pqc_scoreboard extends uvm_component;
        `uvm_component_utils(pqc_scoreboard)
        typedef struct {
            bit [7:0] addr;
            bit [31:0] value, mask;
            string label;
        } expected_read_t;
        expected_read_t expected[$];
        uvm_analysis_imp#(axi_item,pqc_scoreboard) observed;
        int checked;
        function new(string name, uvm_component parent); super.new(name,parent); endfunction
        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            observed=new("observed",this);
        endfunction
        function void expect_read(bit [7:0] addr, bit [31:0] value,
                                  bit [31:0] mask, string label);
            expected_read_t e;
            e.addr=addr; e.value=value; e.mask=mask; e.label=label;
            expected.push_back(e);
        endfunction
        function void write(axi_item tr);
            expected_read_t e;
            if (tr.resp != 0) `uvm_error("AXI_RESP",$sformatf("read %02h: RRESP=%d",tr.addr,tr.resp))
            if (expected.size() == 0) return; // STATUS polls are not golden checks.
            e=expected.pop_front();
            checked++;
            if (tr.addr !== e.addr || (tr.rdata & e.mask) !== (e.value & e.mask))
                `uvm_error("MISMATCH",$sformatf("%s addr=%02h got=%08h expected=%08h mask=%08h",
                            e.label,tr.addr,tr.rdata,e.value,e.mask))
        endfunction
        function void report_phase(uvm_phase phase);
            if (expected.size() != 0) `uvm_error("MISSING",$sformatf("%0d expected reads missing",expected.size()))
            if (checked == 0) `uvm_error("EMPTY", "No golden comparisons executed")
            `uvm_info("SUMMARY",$sformatf("%0d golden read comparisons",checked),UVM_LOW)
        endfunction
    endclass

`ifdef PQC_FCOV
    // Functional coverage of the AXI control interface and the six operations.
    // Active on simulators with covergroup support (e.g. Xcelium); 
    // under Verilator so the existing run.sh flow is unchanged.
    class pqc_coverage extends uvm_component;
        `uvm_component_utils(pqc_coverage)
        uvm_analysis_imp_rd#(axi_item, pqc_coverage) read_ap;
        uvm_analysis_imp_wr#(axi_item, pqc_coverage) write_ap;

        bit [7:0] s_raddr, s_waddr;
        bit [1:0] s_rresp, s_bresp;
        bit       s_status_done;
        bit [3:0] s_ctrl_engine;
        bit       s_ctrl_start;
        int       s_op;

        covergroup cg_read;
            option.per_instance = 1;
            raddr : coverpoint s_raddr {
                bins status     = {STATUS};
                bins mem_rdata  = {MEM_RDATA};
                bins ctilde     = {CTILDE_DATA};
                bins other      = default;
            }
            rresp : coverpoint s_rresp { bins okay = {0}; bins error = {[1:3]}; }
        endgroup

        covergroup cg_status;
            option.per_instance = 1;
            done : coverpoint s_status_done { bins busy = {0}; bins done = {1}; }
        endgroup

        covergroup cg_write;
            option.per_instance = 1;
            waddr : coverpoint s_waddr {
                bins ctrl        = {CTRL};
                bins seed_addr   = {SEED_ADDR};
                bins seed_data   = {SEED_DATA};
                bins mem_addr    = {MEM_ADDR};
                bins mem_wdata   = {MEM_WDATA};
                bins ctilde_addr = {CTILDE_ADDR};
                bins other       = default;
            }
            bresp : coverpoint s_bresp { bins okay = {0}; bins error = {[1:3]}; }
        endgroup

        covergroup cg_ctrl;
            option.per_instance = 1;
            engine : coverpoint s_ctrl_engine {
                bins kyber_keygen  = {0};
                bins kyber_encrypt = {1};
                bins kyber_decrypt = {2};
                bins dil_keygen    = {3};
                bins dil_sign      = {4};
                bins dil_verify    = {5};
            }
            start : coverpoint s_ctrl_start { bins idle = {0}; bins go = {1}; }
            engine_x_start : cross engine, start;
        endgroup

        covergroup cg_op;
            option.per_instance = 1;
            op : coverpoint s_op {
                bins kyber_keygen  = {0};
                bins kyber_encrypt = {1};
                bins kyber_decrypt = {2};
                bins dil_keygen    = {3};
                bins dil_sign      = {4};
                bins dil_verify    = {5};
            }
        endgroup

        function new(string name, uvm_component parent);
            super.new(name, parent);
            cg_read   = new();
            cg_status = new();
            cg_write  = new();
            cg_ctrl   = new();
            cg_op     = new();
        endfunction
        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            read_ap  = new("read_ap", this);
            write_ap = new("write_ap", this);
        endfunction
        // from axi_monitor.observed (completed reads)
        function void write_rd(axi_item tr);
            s_raddr = tr.addr; s_rresp = tr.resp;
            cg_read.sample();
            if (tr.addr == STATUS) begin
                s_status_done = tr.rdata[1];
                cg_status.sample();
            end
        endfunction
        // from axi_monitor.observed_wr (completed writes)
        function void write_wr(axi_item tr);
            s_waddr = tr.addr; s_bresp = tr.resp;
            cg_write.sample();
            if (tr.addr == CTRL) begin
                s_ctrl_engine = tr.data[7:4];
                s_ctrl_start  = tr.data[0];
                cg_ctrl.sample();
            end
        endfunction
        function void sample_op(int op);
            s_op = op;
            cg_op.sample();
        endfunction
        function void report_phase(uvm_phase phase);
            `uvm_info("COV","functional coverage sampled; generate the report with xcrg/export_xsim_coverage (XSim) or imc (Xcelium)",UVM_LOW)
        endfunction
    endclass
`endif

    class pqc_env extends uvm_env;
        `uvm_component_utils(pqc_env)
        axi_agent axi;
        pqc_scoreboard scoreboard;
`ifdef PQC_FCOV
        pqc_coverage cov;
`endif
        function new(string name, uvm_component parent); super.new(name,parent); endfunction
        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            axi=axi_agent::type_id::create("axi",this);
            scoreboard=pqc_scoreboard::type_id::create("scoreboard",this);
`ifdef PQC_FCOV
            cov=pqc_coverage::type_id::create("cov",this);
`endif
        endfunction
        function void connect_phase(uvm_phase phase);
            axi.monitor.observed.connect(scoreboard.observed);
`ifdef PQC_FCOV
            axi.monitor.observed.connect(cov.read_ap);
            axi.monitor.observed_wr.connect(cov.write_ap);
`endif
        endfunction
    endclass

    class pqc_case_seq extends uvm_sequence#(axi_item);
        `uvm_object_utils(pqc_case_seq)
        pqc_scoreboard scoreboard;
        string plan;
        bit [31:0] words[0:255];
        function new(string name="pqc_case_seq"); super.new(name); endfunction
        task bus_write(bit [7:0] addr, bit [31:0] data);
            axi_item tr=axi_item::type_id::create("wr");
            start_item(tr); tr.is_write=1; tr.addr=addr; tr.data=data; finish_item(tr);
        endtask
        task bus_read(bit [7:0] addr, output bit [31:0] data);
            axi_item tr=axi_item::type_id::create("rd");
            start_item(tr); tr.is_write=0; tr.addr=addr; finish_item(tr);
            data=tr.rdata;
        endtask
        task load_words(string path);
            int f;
            f=$fopen(path,"r");
            if (!f) `uvm_fatal("VECTOR",$sformatf("Missing vector %s",path))
            $fclose(f);
            foreach (words[i]) words[i]='x;
            $readmemh(path,words);
        endtask
        task body();
            int f, n, a, b, i, polls;
            string line, cmd, path;
            bit [31:0] data, status, msg[0:7];
            string vector_path;
            f=$fopen(plan,"r");
            if (!f) `uvm_fatal("PLAN",$sformatf("Missing plan %s",plan))
            while ($fgets(line,f)) begin
                cmd=""; path=""; a=0; b=0;
                n=$sscanf(line,"%s",cmd);
                if (n != 1 || cmd.substr(0,0)=="#") continue;
                if (cmd=="SEED") begin
                    if ($sscanf(line,"%s %d %d %s",cmd,a,b,path)!=4) `uvm_fatal("PLAN",line)
                    load_words(path);
                    for (i=0;i<b;i++) begin
                        bus_write(SEED_ADDR,a+i); bus_write(SEED_DATA,words[i]);
                    end
                end else if (cmd=="LOAD" || cmd=="CHECK" || cmd=="MESSAGE") begin
                    if ($sscanf(line,"%s %d %s",cmd,a,path)!=3) `uvm_fatal("PLAN",line)
                    load_words(path);
                    bus_write(MEM_ADDR,a*256);
                    if (cmd=="LOAD") begin
                        for (i=0;i<256;i++) bus_write(MEM_WDATA,words[i]);
                    end else if (cmd=="CHECK") begin
                        for (i=0;i<256;i++) begin
                            scoreboard.expect_read(MEM_RDATA,words[i],32'h007fffff,
                                                   $sformatf("slot=%0d coeff=%0d %s",a,i,path));
                            bus_read(MEM_RDATA,data);
                        end
                    end else begin
                        foreach (msg[j]) msg[j]=0;
                        for (i=0;i<256;i++) begin
                            bus_read(MEM_RDATA,data);
                            msg[i/32] |= (((((data & 32'h007fffff)*2+1664)/3329)&1) << (i%32));
                        end
                        foreach (msg[j]) if (msg[j] !== words[j])
                            `uvm_error("MESSAGE",$sformatf("word %0d got=%08h expected=%08h",j,msg[j],words[j]))
                    end
                end else if (cmd=="SELECT") begin
                    if ($sscanf(line,"%s %d",cmd,a)!=2) `uvm_fatal("PLAN",line)
                    bus_write(CTRL,a<<4);
                end else if (cmd=="START") begin
                    if ($sscanf(line,"%s %d",cmd,a)!=2) `uvm_fatal("PLAN",line)
                    bus_write(CTRL,(a<<4)|1);
                end else if (cmd=="POLL") begin
                    if ($sscanf(line,"%s %d",cmd,a)!=2) `uvm_fatal("PLAN",line)
                    polls=0; status=0;
                    while (!status[1] && polls<a) begin
                        bus_read(STATUS,status); polls++;
                    end
                    if (!status[1]) `uvm_fatal("POLL_TIMEOUT",$sformatf("%s exceeded %0d polls",plan,a))
                    `uvm_info("DONE",$sformatf("%s status=%08h polls=%0d",plan,status,polls),UVM_LOW)
                end else if (cmd=="STATUS") begin
                    if ($sscanf(line,"%s %d %d",cmd,a,b)!=3) `uvm_fatal("PLAN",line)
                    scoreboard.expect_read(STATUS,b,a,"STATUS");
                    bus_read(STATUS,data);
                end else if (cmd=="CTILDE") begin
                    if ($sscanf(line,"%s %d %s",cmd,a,path)!=3) `uvm_fatal("PLAN",line)
                    load_words(path);
                    for (i=0;i<a;i++) begin
                        bus_write(CTILDE_ADDR,i);
                        scoreboard.expect_read(CTILDE_DATA,words[i],32'hffffffff,
                                               $sformatf("c_tilde[%0d]",i));
                        bus_read(CTILDE_DATA,data);
                    end
                end else `uvm_fatal("PLAN",$sformatf("Unknown command %s",cmd))
            end
            $fclose(f);
        endtask
    endclass

    class pqc_axi_test extends uvm_test;
        `uvm_component_utils(pqc_axi_test)
        pqc_env env;
        function new(string name, uvm_component parent); super.new(name,parent); endfunction
        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env=pqc_env::type_id::create("env",this);
        endfunction
        task run_phase(uvm_phase phase);
            pqc_case_seq seq;
            int op;
            if (!$value$plusargs("PQC_OP=%d",op) || op<0 || op>5)
                `uvm_fatal("OP", "Select one of six tests with +PQC_OP=0..5")
            phase.raise_objection(this);
            seq=pqc_case_seq::type_id::create("seq");
            seq.plan=$sformatf("plans/op%0d.plan",op);
            seq.scoreboard=env.scoreboard;
            seq.start(env.axi.sequencer);
`ifdef PQC_FCOV
            env.cov.sample_op(op);
`endif
            phase.drop_objection(this);
        endtask
    endclass
endpackage
