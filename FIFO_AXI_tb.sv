module FIFO_AXI_tb_sv;
    logic clk, rst;
    logic s_tvalid;
    logic [7:0] s_tdata;
    logic s_tready;
    logic m_tvalid;
    logic [7:0] m_tdata;
    logic m_tready;

    FIFO_AXI_wrapper FIFO_AXI (.clock (clk), .reset (rst), .s_tvalid (s_tvalid), .s_tdata (s_tdata), .s_tready (s_tready), .m_tvalid (m_tvalid), .m_tdata (m_tdata), .m_tready (m_tready));

    //Generating clock
    initial
    begin
        clk = 1'b0;
        forever
        begin
            #5;
            clk = ~clk;
        end
    end

    //Asserting reset
    initial
    begin
        rst = 1'b0;
        #20;
        rst = 1'b1;
    end

    class AXI_Transaction;
    //Slave side stimulus
    rand logic [7:0] ip;        //data to push in the FIFO
    rand logic [7:0] s_tdelay;  //delay before asserting s_tvalid for handshake with s_tready

    //Master side stimulus
    rand logic [7:0] m_tdelay;        //delay to hold m_tready low before handshake with m_tvalid

    //Observation
    logic [7:0] op;             //output of wrapper seen by the monitor

    //Constraints
    //Declaring a range for the delays because any random delay would create long "no action" periods
    constraint s_tdelay_range {s_tdelay inside {[0:3]};}
    constraint m_tdelay_range {m_tdelay inside {[0:3]};}
    endclass

    class AXI_Generator;
    int num_transactions;
    mailbox #(AXI_Transaction) g2md;
    mailbox #(AXI_Transaction) g2sd;

    function new (int num_transactions, mailbox #(AXI_Transaction) g2md, mailbox #(AXI_Transaction) g2sd);
        this.num_transactions = num_transactions;
        this.g2md = g2md;
        this.g2sd = g2sd;
    endfunction

    task run();
        AXI_Transaction t;

        for (int i = 0; i < num_transactions; i++)
        begin
            t = new ();
            if (t.randomize ())
            begin
                g2md.put(t);
                g2sd.put(t);
            end
            else
                $display ("Randomization Failed at transaction %0d", i);
        end
    endtask
    endclass

    class AXI_SlaveDriver;
    int num_transactions;
    mailbox #(AXI_Transaction) g2sd;

    function new (int num_transactions, mailbox #(AXI_Transaction) g2sd);
    this.num_transactions = num_transactions;
    this.g2sd = g2sd;
    endfunction

    task run ();
    AXI_Transaction t;

    for (int i = 0; i < num_transactions; i++)
    begin
        g2sd.get(t);
        //$display("[%0t] DRIVER iter %0d: ip=%h s_tdelay=%0d", $time, i, t.ip, t.s_tdelay);
        
        //Idle phase
        s_tvalid = 0;
        repeat (t.s_tdelay) @ (posedge clk);

        #1;

        //Offer phase
        s_tvalid = 1;
        s_tdata = t.ip;

        //Hold until handshake phase
        do @ (posedge clk);
        while (!s_tready);

        #1;

        //Release phase
        s_tvalid = 0;
        s_tdata = 0;
    end
    endtask
    endclass

    class AXI_MasterDriver;
    int num_transactions;
    mailbox #(AXI_Transaction) g2md;

    function new (int num_transactions, mailbox #(AXI_Transaction) g2md);
    this.num_transactions = num_transactions;
    this.g2md = g2md;
    endfunction

    task run ();
    AXI_Transaction t;

    for (int i = 0; i < num_transactions; i++)
    begin
        g2md.get(t);

        //Backpressure phase to create intentional stalls making the FIFO to fill up and exercise m_tvalid stability
        m_tready = 0;
        repeat (t.m_tdelay) @ (posedge clk);

        #1;

        //Handshake phase
        m_tready = 1;
        do @ (posedge clk);
        while (!m_tvalid);

        #1;

        //Release phase
        m_tready = 0;
    end
    endtask
    endclass

    class AXI_Monitor;
    int slave_count = 0;
    int master_count = 0;
    
    mailbox #(AXI_Transaction) m2s_slave;
    mailbox #(AXI_Transaction) m2s_master;

    function new (mailbox #(AXI_Transaction) m2s_slave, mailbox #(AXI_Transaction) m2s_master);
    this.m2s_slave = m2s_slave;
    this.m2s_master = m2s_master;
    endfunction

    task run ();

        forever
        begin
            @ (posedge clk);
            if (s_tready && s_tvalid)
            begin
                AXI_Transaction t;
                slave_count++;
                $display("[%0t] SLAVE handshake #%0d: data=%h", $time, slave_count, s_tdata);
                t = new ();
                t.op = s_tdata;
                m2s_slave.put(t);
            end
            if (m_tready && m_tvalid)
            begin
                AXI_Transaction t;
                master_count++;
                $display("[%0t] MASTER handshake #%0d: data=%h", $time, master_count, m_tdata);
                t = new ();
                t.op = m_tdata;
                m2s_master.put(t);
            end
        end
    endtask
    endclass

    class AXI_Scoreboard;
    int num_transactions;
    mailbox #(AXI_Transaction) m2s_slave;
    mailbox #(AXI_Transaction) m2s_master;

    //Reference queue to hold expected values
    bit [7:0] ref_queue [$];

    //Variable to keep track of the number of errors
    int errors = 0;

    //Expected Output
    bit [7:0] exp_op;

    //Successful operation counter
    int success = 0;

    function new (int num_transactions, mailbox #(AXI_Transaction) m2s_slave, mailbox #(AXI_Transaction) m2s_master);
    this.num_transactions = num_transactions;
    this.m2s_slave = m2s_slave;
    this.m2s_master = m2s_master;
    endfunction

    task run();

    fork
        //Slave Side
        forever
        begin
            AXI_Transaction t;
            m2s_slave.get (t);
            ref_queue.push_back (t.op);
        end

        //Master Side
        forever
        begin
            AXI_Transaction t;
            m2s_master.get (t);

            if (!ref_queue.size())
            begin
                $display ("Underflow");
                errors += 1;
            end
            else
            begin
                exp_op = ref_queue.pop_front();
                if (exp_op !== t.op)
                    begin
                        $display ("Output mismatch");
                        errors += 1;
                    end
                else
                    success += 1;
            end
            if (success + errors == num_transactions)
                break;
        end
    join_any
    disable fork;

    //Checking if the reference queue is empty or not
    if (ref_queue.size() != 0)
    begin
        $display ("The reference queue is not empty and %0d elements are remaining", ref_queue.size());
        errors += ref_queue.size();
    end

    //Report
    $display ("Total number of transactions = %0d", num_transactions);
    $display ("Total number of verifications done = %0d", success);
    $display ("Total number of errors = %0d", errors);

    if (errors > 0)
        $display ("Fail, No. of errors = %0d", errors);
    else
        $display ("Pass, No. of errors = %0d", errors);
    endtask
    endclass

    //Declaring mailbox handles
    mailbox #(AXI_Transaction) g2sd;
    mailbox #(AXI_Transaction) g2md;
    mailbox #(AXI_Transaction) m2s_slave;
    mailbox #(AXI_Transaction) m2s_master;

    //Declaring class handles
    AXI_Generator gen;
    AXI_SlaveDriver sd;
    AXI_MasterDriver md;
    AXI_Monitor mn;
    AXI_Scoreboard sb;

    //Number of transactions
    int num_transactions = 100;

    //Main block
    initial
    begin
        //Creating mailbox instances
        g2sd = new ();
        g2md = new ();
        m2s_slave = new ();
        m2s_master = new ();

        //Creating class instances
        gen = new (num_transactions, g2md, g2sd);
        sd = new (num_transactions, g2sd);
        md = new (num_transactions, g2md);
        mn = new (m2s_slave, m2s_master);
        sb = new (num_transactions, m2s_slave, m2s_master);

        //Delay for reset to assert
        wait (rst == 1); 
        @ (posedge clk);

        fork
            gen.run ();
            sd.run ();
            md.run ();
            mn.run ();
        join_none

        sb.run ();
        disable fork;

        $finish;
    end
endmodule