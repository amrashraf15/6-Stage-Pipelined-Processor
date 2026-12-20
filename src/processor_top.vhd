library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.control_unit.all;

entity processor is
    generic (
        DYNAMIC_PREDICTION : boolean := false;
        MEMORY_FILE : string := "testbench/programs/demo.mem";
        REPORT_PERFORMANCE : boolean := false
    );
    port (
        input_port : in std_logic_vector(31 downto 0);
        reset, interrupt, clk_input : in std_logic;
        output_port : out std_logic_vector(31 downto 0);
        clk_enable : out std_logic
    );
end entity;

architecture rtl of processor is
    subtype word_t is std_logic_vector(31 downto 0);
    subtype addr_t is unsigned(11 downto 0);
    subtype flags_t is std_logic_vector(3 downto 0);
    constant ZERO : word_t := (others => '0');
    type run_state_t is (boot_request, vector_response, running, external_vector, software_vector);
    signal state : run_state_t := boot_request;
    signal fetch_pc, next_request, stack_pointer, sp_step, output_value : word_t := ZERO;
    signal flags, saved_flags, flags_before_alu : flags_t := "0000";
    signal halted, serial_pending, interrupt_pending, software_index_b : boolean := false;
    signal servicing_irq : boolean := false;
    signal interrupt_previous : std_logic := '0';
    signal interrupt_edge, pipeline_empty, start_interrupt : boolean;
    signal resume_fetch, completing_return, fetch_request, want_fetch, collision : boolean;
    signal ram_address, data_address : addr_t;
    signal ram_read, data_read, ram_write, register_enable_a : std_logic;
    signal ram_write_data, ram_read_data, instruction : word_t;
    signal data_access : boolean;
    signal conditional_in_fetch, update_predictor, actual_taken, dynamic_taken : std_logic;

    -- The RAM output itself holds the instruction across a load interlock.
    signal if_valid : boolean := false;
    signal sampled_input : word_t := ZERO;
    signal decode_opcode : opcode_t;
    signal decode_controls : control_t;
    signal decode_immediate, auxiliary : word_t;
    signal source_a, source_b : register_t;
    signal fetch_prediction, load_stall, issue_instruction, issue_serial : boolean;
    signal branch_taken, redirect, popping, pushing, start_swap : boolean;

    -- One result lane per stage. Only the write controls qualify forwarding.
    type decode_t is record
        valid, prediction, tail, vector_index : boolean;
        opcode : opcode_t;
        a, b, rd : register_t;
        aux : word_t;
    end record;
    type packet_t is record
        valid, write_reg, rd_mem, wr_mem, swap_head : boolean;
        opcode : opcode_t;
        rd : register_t;
        value : word_t;
    end record;
    constant EMPTY : packet_t := (false,false,false,false,false,OP_NOP,"000",ZERO);
    signal id_ex : decode_t := (false,false,false,false,OP_NOP,"000","000","000",ZERO);
    signal ex1_ex2, ex2_mem, mem_wb : packet_t := EMPTY;
    signal ex_ctrl : control_t;
    signal ex_pred, ex_vector, mem_vector, wb_vector : boolean := false;
    signal address_base, address_offset, mem_address : addr_t := (others=>'0');
    signal read_a, read_b, high_a, high_b, operand_a, operand_b, alu_b, alu_result, wb_data : word_t;
    signal alu_z, alu_n, alu_c : std_logic;
    signal sel : std_logic_vector(2 downto 0);

    -- Select one source. The SWAP tail masks its head but keeps older matches.
    function bypass(idx : register_t; original, high : word_t;
                    newest, older, wb : packet_t; wb_value : word_t; skip_head : boolean := false; use_aux : boolean := false; aux : word_t := ZERO) return word_t is
        variable x,y,z : boolean;
        variable r : word_t;
    begin
        x := not skip_head and newest.write_reg and newest.rd=idx;
        y := older.write_reg and older.rd=idx;
        z := wb.write_reg and wb.rd=idx;
        r := (others=>'0');
        if use_aux then r:=aux; end if;
        if x and not use_aux then r:=r or newest.value; end if;
        if not x and y and not use_aux then r:=r or older.value; end if;
        if not (x or y) and z and not use_aux then r:=r or wb_value; end if;
        if not (x or y or z or use_aux) and idx(2)='0' then r:=r or original; end if;
        if not (x or y or z or use_aux) and idx(2)='1' then r:=r or high; end if;
        return r;
    end function;

    function depends(ctrl : control_t; a,b,d : register_t) return boolean is
    begin
        return (ctrl.use_a and a=d) or (ctrl.use_b and b=d);
    end function;
begin
    output_port <= output_value;
    clk_enable <= '0' when halted and reset='0' else '1';
    memory : entity work.unified_memory
        generic map (MEMORY_FILE => MEMORY_FILE)
        port map (clk_input, data_address, data_read, ram_write, ram_write_data,
                  ram_read_data, ram_address, ram_read, instruction);
    regfile : entity work.register_file
        port map (clk_input,reset,id_ex.a,id_ex.b,mem_wb.rd,register_enable_a,
                  wb_data,read_a,read_b,high_a,high_b);
    alu_inst : entity work.alu
        port map (operand_a,alu_b,sel,flags_before_alu(2),alu_result,alu_z,alu_n,alu_c);

    dynamic_predictor : if DYNAMIC_PREDICTION generate
        conditional_in_fetch <= '1' when if_valid and conditional_branch(decode_opcode) else '0';
        update_predictor <= '1' when ex1_ex2.valid and conditional_branch(ex1_ex2.opcode) else '0';
        actual_taken <= '1' when branch_taken else '0';
        predictor : entity work.branch_predictor
            port map (clk_input,reset,conditional_in_fetch,update_predictor,actual_taken,dynamic_taken);
    end generate;
    static_predictor : if not DYNAMIC_PREDICTION generate
        dynamic_taken <= '0';
    end generate;

    -- Decode. The PC already points at the word following this instruction.
    decode_opcode <= instruction(31 downto 27);
    decode_controls <= decode(decode_opcode);
    source_a <= instruction(23 downto 21);
    source_b <= instruction(20 downto 18);
    decode_immediate <= std_logic_vector(resize(signed(instruction(17 downto 2)),32))
        when decode_opcode=OP_IADD else x"0000" & instruction(17 downto 2);
    fetch_prediction <= decode_opcode=OP_JMP or decode_opcode=OP_CALL or dynamic_taken='1';
    auxiliary <= sampled_input when decode_opcode=OP_IN and not start_interrupt else
                 fetch_pc when start_interrupt or decode_opcode=OP_CALL or decode_opcode=OP_INT or dynamic_taken='1'
                 else decode_immediate;
    load_stall <= if_valid and (
        (id_ex.valid and ex_ctrl.read_memory and ex_ctrl.write_first
            and depends(decode_controls,source_a,source_b,id_ex.rd)) or
        (ex1_ex2.rd_mem and ex1_ex2.write_reg
            and depends(decode_controls,source_a,source_b,ex1_ex2.rd)));
    issue_instruction <= state=running and if_valid and not load_stall and not redirect
                         and not serial_pending and not halted;
    issue_serial <= issue_instruction and serial_instruction(decode_opcode);

    -- EX1 uses registered selectors. A write on the ID/EX edge is already
    -- visible at the asynchronous read ports. No extra Decode bypass is needed.
    ex_ctrl <= decode(id_ex.opcode);
    wb_data <= ram_read_data when mem_wb.rd_mem else mem_wb.value;
    register_enable_a <= '1' when mem_wb.write_reg and not halted else '0';
    operand_a <= bypass(id_ex.a,read_a,high_a,ex1_ex2,ex2_mem,mem_wb,wb_data);
    operand_b <= bypass(id_ex.b,read_b,high_b,ex1_ex2,ex2_mem,mem_wb,wb_data,id_ex.tail,not ex_ctrl.use_b,id_ex.aux);
    alu_b <= operand_b;
    sel <= ex_ctrl.alu_select;
    start_swap <= id_ex.valid and ex_ctrl.write_second and not id_ex.tail and not redirect;

    -- Stack arithmetic is shared between +/-1 and IRQ entry.
    popping <= id_ex.opcode=OP_POP or id_ex.opcode=OP_RTI or id_ex.opcode=OP_RET;
    pushing <= id_ex.opcode=OP_PUSH or id_ex.opcode=OP_CALL or id_ex.opcode=OP_INT;
    process(stack_pointer,popping)
        variable delta : unsigned(31 downto 0);
    begin
        delta := (others=>'1');
        if popping then delta := to_unsigned(1,32); end if;
        sp_step <= std_logic_vector(unsigned(stack_pointer)+delta);
    end process;

    -- EX2 resolves conditional branches. The alternate PC travelled on the
    -- result lane. Unconditional targets were already selected at fetch.
    branch_taken <= ex1_ex2.valid and (
        (ex1_ex2.opcode=OP_JZ and flags(0)='1') or
        (ex1_ex2.opcode=OP_JN and flags(1)='1') or
        (ex1_ex2.opcode=OP_JC and flags(2)='1'));
    redirect <= ex1_ex2.valid and conditional_branch(ex1_ex2.opcode)
                and (branch_taken /= ex_pred);
    process(flags,branch_taken,ex1_ex2)
        variable f : flags_t;
    begin
        f := flags;
        if branch_taken then
            case ex1_ex2.opcode is
                when OP_JZ => f(0) := '0';
                when OP_JN => f(1) := '0';
                when OP_JC => f(2) := '0';
                when others => null;
            end case;
        end if;
        flags_before_alu <= f;
    end process;

    interrupt_edge <= interrupt='1' and interrupt_previous='0';
    pipeline_empty <= not (if_valid or id_ex.valid or ex1_ex2.valid or ex2_mem.valid or mem_wb.valid);
    start_interrupt <= state=running and not halted and not serial_pending
                       and interrupt_pending and pipeline_empty;
    completing_return <= state=running and mem_wb.valid and
                         (mem_wb.opcode=OP_RET or mem_wb.opcode=OP_RTI);
    data_access <= ex2_mem.rd_mem or ex2_mem.wr_mem;
    data_port : process(state,reset,halted,
                        ex2_mem,mem_address,software_index_b)
    begin
        data_read <= '0';
        ram_write <= '0';
        data_address <= mem_address;
        ram_write_data <= ex2_mem.value;
        if reset='0' and not halted then
            case state is
                when boot_request | external_vector | software_vector =>
                    data_read <= '1';
                    data_address <= (others=>'0');
                    if state=external_vector then data_address(0)<='1'; end if;
                    if state=software_vector then
                        data_address(1)<='1';
                        if software_index_b then data_address(0)<='1'; end if;
                    end if;
                when running =>
                    if ex2_mem.rd_mem then data_read <= '1';
                    elsif ex2_mem.wr_mem then ram_write <= '1';
                    end if;
                when others => null;
            end case;
        end if;
    end process;

    process(state, completing_return, ram_read_data, redirect, ex1_ex2,
            issue_instruction, fetch_prediction, instruction, fetch_pc)
    begin
        if state=vector_response or completing_return then
            next_request <= ram_read_data;
        elsif redirect then
            if DYNAMIC_PREDICTION then next_request <= ex1_ex2.value;
            else next_request <= x"0000" & ex1_ex2.value(15 downto 0); end if;
        elsif issue_instruction and fetch_prediction then
            next_request <= x"0000" & instruction(17 downto 2);
        else next_request <= fetch_pc; end if;
    end process;
    ram_address <= unsigned(next_request(11 downto 0));
    collision <= ram_write='1' and ram_address=data_address;
    want_fetch <= reset='0' and not halted and not interrupt_edge and not interrupt_pending;
    resume_fetch <= want_fetch and (state=vector_response or completing_return);
    fetch_request <= want_fetch and state=running and not collision and
        (redirect or (not serial_pending and not issue_serial and not load_stall and
                      not (issue_instruction and decode_opcode=OP_SWAP)));
    ram_read <= '1' when fetch_request or resume_fetch else '0';

    process(clk_input)
    begin
        if rising_edge(clk_input) then
            if reset='1' then
                state <= boot_request;
                fetch_pc <= ZERO;
                stack_pointer <= x"00000FFF";
                flags <= "0000";
                saved_flags <= "0000";
                output_value <= ZERO;
                interrupt_pending <= false;
                servicing_irq <= false;
                interrupt_previous <= '0';
                serial_pending <= false;
                halted <= false;
                if_valid <= false;
                id_ex.valid <= false;
                ex1_ex2 <= EMPTY;
                ex2_mem <= EMPTY;
                mem_wb <= EMPTY;
            elsif not halted then
                interrupt_previous <= interrupt;
                if interrupt_edge then interrupt_pending <= true; end if;
                if ram_read='1' or redirect or (issue_instruction and fetch_prediction)
                   or completing_return or state=vector_response then
                    fetch_pc <= std_logic_vector(unsigned(next_request) + unsigned'(0=>ram_read));
                    if_valid <= ram_read='1';
                elsif not load_stall then
                    if_valid <= false;
                end if;
                if ram_read='1' then sampled_input <= input_port; end if;

                case state is
                    when boot_request | external_vector | software_vector => state <= vector_response;
                    when vector_response => state <= running;
                    when running =>
                        -- SWAP writes old B to Ra, then old A to Rd. Its second
                        -- beat owns the otherwise empty slot and retires once.
                        id_ex.valid <= issue_instruction or start_swap or start_interrupt;
                        id_ex.tail <= start_swap;
                        if start_swap then
                            -- Re-read old Ra, ignoring only this SWAP's first write.
                            -- Older writes are now in MEM, WB, or the register file.
                            id_ex.b <= id_ex.a;
                        elsif issue_instruction or start_interrupt then
                            -- Insert an internal INT after the accepted instructions drain.
                            if start_interrupt then id_ex.opcode <= OP_INT;
                            else id_ex.opcode <= decode_opcode; end if;
                            id_ex.a <= source_a;
                            id_ex.b <= source_b;
                            id_ex.rd <= instruction(26 downto 24);
                            id_ex.aux <= auxiliary;
                            id_ex.prediction <= fetch_prediction;
                            id_ex.vector_index <= instruction(2)='1';
                        end if;
                        if redirect then serial_pending <= false;
                        elsif issue_serial or start_interrupt then serial_pending <= true;
                        end if;

                        ex1_ex2.valid <= id_ex.valid and not redirect;
                        ex1_ex2.write_reg <= id_ex.valid and not redirect and ex_ctrl.write_first;
                        ex1_ex2.rd_mem <= id_ex.valid and not redirect and ex_ctrl.read_memory;
                        ex1_ex2.wr_mem <= id_ex.valid and not redirect and ex_ctrl.write_memory;
                        ex1_ex2.opcode <= id_ex.opcode;
                        ex1_ex2.value <= alu_result;
                        ex1_ex2.swap_head <= start_swap;
                        if start_swap then ex1_ex2.rd <= id_ex.a; else ex1_ex2.rd <= id_ex.rd; end if;
                        ex_pred <= id_ex.prediction;
                        ex_vector <= id_ex.vector_index;
                        address_offset <= (others=>'0');
                        if id_ex.opcode=OP_LDD or id_ex.opcode=OP_STD then
                            address_base <= unsigned(operand_a(11 downto 0));
                            address_offset <= unsigned(id_ex.aux(11 downto 0));
                        elsif popping then address_base <= unsigned(sp_step(11 downto 0));
                        else address_base <= unsigned(stack_pointer(11 downto 0));
                        end if;
                        flags <= flags_before_alu;
                        if id_ex.valid and not redirect then
                            if ex_ctrl.update_flags then flags <= '0' & alu_c & alu_n & alu_z;
                            elsif id_ex.opcode=OP_SETC then flags(2)<='1'; end if;
                            if pushing or popping then stack_pointer <= sp_step; end if;
                        end if;
                        ex2_mem <= ex1_ex2;
                        mem_address <= address_base + address_offset;
                        mem_vector <= ex_vector;
                        mem_wb <= ex2_mem;
                        wb_vector <= mem_vector;
                        if mem_wb.valid then
                            case mem_wb.opcode is
                                when OP_OUT => output_value <= mem_wb.value;
                                when OP_RET | OP_RTI =>
                                    serial_pending <= false;
                                    if mem_wb.opcode=OP_RTI then flags <= saved_flags; end if;
                                when OP_INT =>
                                    saved_flags <= flags;
                                    software_index_b <= wb_vector;
                                    serial_pending <= false;
                                    if servicing_irq then state <= external_vector;
                                    else state <= software_vector; end if;
                                    servicing_irq <= false;
                                when OP_HLT => halted <= true;
                                when others => null;
                            end case;
                        end if;
                        if start_interrupt then
                            servicing_irq <= true;
                            interrupt_pending <= false;
                        end if;
                end case;
            end if;
        end if;
    end process;
    -- synthesis translate_off
    measure_execution : if REPORT_PERFORMANCE generate
        process (clk_input)
            variable cycles, retired : natural := 0;
            variable request_cycle, halt_cycle : integer := -1;
            variable load_stalls, port_conflicts, redirects : natural := 0;
        begin
            if rising_edge(clk_input) then
                if reset = '1' then
                    cycles := 0;
                    request_cycle := -1;
                    halt_cycle := -1;
                    retired := 0;
                    load_stalls := 0;
                    port_conflicts := 0;
                    redirects := 0;
                elsif not halted then
                    -- Cycle zero is the first rising edge after reset. The port
                    -- drove the address one edge before the RAM accepted it.
                    if issue_instruction and decode_opcode = OP_HLT then
                        halt_cycle := request_cycle;
                    end if;
                    if (fetch_request or resume_fetch) then
                        request_cycle := integer(cycles) - 1;
                    end if;
                    cycles := cycles + 1;
                    if state = running then
                        if redirect then
                            redirects := redirects + 1;
                        elsif load_stall then
                            load_stalls := load_stalls + 1;
                        end if;
                        if data_access then
                            port_conflicts := port_conflicts + 1;
                        end if;
                        if mem_wb.valid and not mem_wb.swap_head and not servicing_irq then
                            retired := retired + 1;
                            if mem_wb.opcode = OP_HLT then
                                if retired > 1 then
                                    report "TA_CPI cycles=" & integer'image(halt_cycle) &
                                        " instructions=" & integer'image(retired-1) &
                                        " cpi=" & real'image(real(halt_cycle)/real(retired-1));
                                end if;
                                report "INTERNAL PERF cycles=" & integer'image(cycles) &
                                    " retired=" & integer'image(retired) &
                                    " cpi=" & real'image(real(cycles) / real(retired)) &
                                    " load_stalls=" & integer'image(load_stalls) &
                                    " data_port_cycles=" & integer'image(port_conflicts) &
                                    " redirects=" & integer'image(redirects);
                            end if;
                        end if;
                    end if;
                end if;
            end if;
        end process;
    end generate;
    -- synthesis translate_on
end architecture;
