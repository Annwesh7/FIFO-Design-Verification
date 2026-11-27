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
        
        //Idle phase
        s_tvalid = 0;
        repeat (t.s_tdelay) @ (posedge clk);

        //Offer phase
        s_tvalid = 1;
        s_tdata = t.ip;

        //Hold until handshake phase
        do @ (posedge clk);
        while (!s_tready);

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

        //Handshake phase
        m_tready = 1;
        do @ (posedge clk);
        while (!m_tvalid);

        //Release phase
        m_tready = 0;
    end
    endtask
endclass

class AXI_Monitor;
    mailbox #(AXI_Transaction) m2s_slave;
    mailbox #(AXI_Transaction) m2s_master;

    function new (mailbox #(AXI_Transaction) m2s_slave, mailbox #(AXI_Transaction) m2s_master);
    this.m2s_slave = m2s_slave;
    this.m2s_master = m2s_master;
    endfunction

    task run ();
    AXI_Transaction t;

        forever
        begin
            @ (posedge clk);
            if (s_tready && s_tvalid)
            begin
                t = new ();
                t.op = s_tdata;
                m2s_slave.put(t);
            end
            if (m_tready && m_tvalid)
            begin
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
    AXI_Transaction t;

    fork
        //Slave Side
        forever
        begin
            m2s_slave.get (t);
            ref_queue.push_back (t.op);
        end

        //Master Side
        forever
        begin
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