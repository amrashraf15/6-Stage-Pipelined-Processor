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
    subtype act_t is std_logic_vector(2 downto 0);
    subtype ex_act_t is std_logic_vector(3 downto 0);
    subtype state_t is std_logic_vector(2 downto 0);

    constant ZERO : word_t := (others => '0');

    -- State encoding: bit 2 = 0 means vector read, bits 1..0 = RAM vector address 0..3.
    constant ST_BOOT : state_t := "000";
    constant ST_EXT  : state_t := "001";
    constant ST_SW0  : state_t := "010";
    constant ST_SW1  : state_t := "011";
    constant ST_RESP : state_t := "100";
    constant ST_RUN  : state_t := "101";

    -- Bit 2 = 1 selects HLT ("100") or interrupt vector entry ('0' & bits 1..0 = ST_EXT/SW0/SW1).
    constant ACT_NONE : act_t := "000";
    constant ACT_OUT  : act_t := "001";
    constant ACT_RET  : act_t := "010";
    constant ACT_RTI  : act_t := "011";
    constant ACT_HLT  : act_t := "100";
    constant ACT_IRQ  : act_t := "101";
    constant ACT_INT0 : act_t := "110";
    constant ACT_INT1 : act_t := "111";

    -- Align bits 1..0 directly with OP_JC ("11000"), OP_JZ ("11010"), OP_JN ("11011").
    constant EX_JC : ex_act_t := "1000";
    constant EX_JZ : ex_act_t := "1010";
    constant EX_JN : ex_act_t := "1011";

    signal state : state_t := ST_BOOT;

    -- True 32-bit architectural PC and SP; sliced (11 downto 0) only at RAM ports.
    signal fetch_pc, next_request, stack_pointer, output_value : word_t := ZERO;
    signal flags, saved_flags, flags_before_alu : flags_t := "0000";
    signal halted, serial_pending, interrupt_pending : boolean := false;
    signal interrupt_previous : std_logic := '0';
    signal interrupt_edge, pipeline_empty, start_interrupt : boolean;
    signal resume_fetch, completing_return, fetch_request, want_fetch, collision : boolean;
    signal ram_address, data_address : addr_t;
    signal ram_read, data_read, ram_write, register_enable_a : std_logic;
    signal ram_write_data, ram_read_data, instruction : word_t;
    signal conditional_in_fetch, update_predictor, actual_taken, dynamic_taken : std_logic;

    signal if_valid : boolean := false;
    signal decode_opcode : opcode_t;
    signal decode_controls : control_t;
    signal auxiliary : word_t;
    signal source_a, source_b : register_t;
    signal fetch_prediction, load_stall, issue_instruction, issue_serial : boolean;
    signal branch_taken, redirect, popping, pushing, start_swap : boolean;

    type decode_t is record
        valid, prediction, tail : boolean;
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

    signal id_ex : decode_t := (false, false, false, OP_NOP, "000", "000", "000", ZERO);

    -- Separate control/data signals so pure datapath pipeline FFs need no sclr/ena.
    -- Register file and OUT commit strictly in WB (stage 6); LDD/STD address adds in EX2 (stage 4).
    signal ex1_valid, ex1_write_reg, ex1_rd_mem, ex1_wr_mem : boolean := false;
    signal ex1_rd : register_t := "000";
    signal ex1_value : word_t := ZERO;
    signal ex1_act : ex_act_t := (others => '0');
    signal ex_pred : boolean := false;

    signal ex2_valid, ex2_write_reg, ex2_rd_mem, ex2_wr_mem : boolean := false;
    signal ex2_rd : register_t := "000";
    signal ex2_value : word_t := ZERO;
    signal ex2_act : act_t := ACT_NONE;

    signal wb_valid, wb_write_reg, wb_rd_mem : boolean := false;
    signal wb_rd : register_t := "000";
    signal wb_value : word_t := ZERO;
    signal wb_act : act_t := ACT_NONE;

    -- synthesis translate_off
    signal is_hw_irq, ex1_swap_head, ex2_swap_head, wb_swap_head : boolean := false;
    signal data_access : boolean;
    signal wb_opcode : opcode_t;
    signal mem_wb : packet_t;
    -- synthesis translate_on

    signal address_base, address_offset, mem_address : addr_t := (others => '0');
    signal ex_ctrl : control_t;
    signal read_a, read_b, operand_a, alu_b, alu_result, wb_data : word_t;
    signal sel_a, sel_b, pc_sel, aux_sel : std_logic_vector(1 downto 0);
    signal alu_z, alu_n, alu_c : std_logic;
    signal sel : std_logic_vector(2 downto 0);

    -- Preserve clean 5-LUT/6-LUT mux boundaries so Quartus does not duplicate
    -- operand muxes across the ALU entity port boundary.
    attribute keep : boolean;
    attribute keep of operand_a, alu_b : signal is true;

    function depends(ctrl : control_t; a, b, d : register_t) return boolean is
    begin
        return (ctrl.use_a and a = d) or (ctrl.use_b and b = d);
    end function;
begin
    -- synthesis translate_off
    with wb_act select wb_opcode <=
        OP_OUT when ACT_OUT,
        OP_RET when ACT_RET,
        OP_RTI when ACT_RTI,
        OP_INT when ACT_INT0 | ACT_INT1,
        OP_HLT when ACT_HLT,
        OP_NOP when others;

    mem_wb <= (
        valid     => wb_valid,
        write_reg => wb_write_reg,
        rd_mem    => wb_rd_mem,
        wr_mem    => false,
        swap_head => wb_swap_head,
        opcode    => wb_opcode,
        rd        => wb_rd,
        value     => wb_value
    );
    data_access <= ex2_rd_mem or ex2_wr_mem;
    -- synthesis translate_on

    output_port <= output_value;
    clk_enable <= '0' when halted and reset = '0' else '1';

    memory : entity work.unified_memory
        generic map (MEMORY_FILE => MEMORY_FILE)
        port map (clk_input, data_address, data_read, ram_write, ram_write_data,
                  ram_read_data, ram_address, ram_read, instruction);
    regfile : entity work.register_file
        port map (clk_input, reset, id_ex.a, id_ex.b, wb_rd, register_enable_a,
                  wb_data, read_a, read_b);
    alu_inst : entity work.alu
        port map (operand_a, alu_b, sel, flags_before_alu(2), alu_result, alu_z, alu_n, alu_c);

    dynamic_predictor : if DYNAMIC_PREDICTION generate
        conditional_in_fetch <= '1' when if_valid and conditional_branch(decode_opcode) else '0';
        update_predictor <= '1' when ex1_valid and ex1_act(3) = '1' else '0';
        actual_taken <= '1' when branch_taken else '0';
        predictor : entity work.branch_predictor
            port map (clk_input, reset, conditional_in_fetch, update_predictor, actual_taken, dynamic_taken);
    end generate;
    static_predictor : if not DYNAMIC_PREDICTION generate
        dynamic_taken <= '0';
    end generate;

    -- Decode. PC already points to the word following this instruction.
    decode_opcode <= instruction(31 downto 27);
    decode_controls <= decode(decode_opcode);
    source_a <= instruction(23 downto 21);
    source_b <= instruction(20 downto 18);
    fetch_prediction <= decode_opcode = OP_JMP or decode_opcode = OP_CALL or dynamic_taken = '1';

    -- 2-bit aux_sel packs upper half into 4-LUTs (fetch_pc / input_port / 0 / 1)
    -- and lower half into 5-LUTs (fetch_pc / input_port / imm16), capturing IN.PORT in ID->EX1.
    aux_sel <= "00" when start_interrupt or decode_opcode = OP_CALL
                         or decode_opcode = OP_INT or dynamic_taken = '1' else
               "01" when decode_opcode = OP_IN else
               "11" when decode_opcode = OP_IADD and instruction(17) = '1' else
               "10";
    with aux_sel select auxiliary(31 downto 16) <=
        fetch_pc(31 downto 16)   when "00",
        input_port(31 downto 16) when "01",
        x"FFFF"                  when "11",
        x"0000"                  when others;
    with aux_sel select auxiliary(15 downto 0) <=
        fetch_pc(15 downto 0)    when "00",
        input_port(15 downto 0)  when "01",
        instruction(17 downto 2) when others;

    -- Stall ONLY on true RAW load-use hazards (LDD/POP producer in EX1 or EX2).
    load_stall <= if_valid and (
        (id_ex.valid and ex_ctrl.read_memory and ex_ctrl.write_first
            and depends(decode_controls, source_a, source_b, id_ex.rd)) or
        (ex1_rd_mem and ex1_write_reg
            and depends(decode_controls, source_a, source_b, ex1_rd)));
    issue_instruction <= state = ST_RUN and if_valid and not load_stall and not redirect
                         and not serial_pending and not halted;
    issue_serial <= issue_instruction and serial_instruction(decode_opcode);

    -- WB: Register file writeback (stage 6).
    wb_data <= ram_read_data when wb_rd_mem else wb_value;
    register_enable_a <= '1' when wb_write_reg and not halted else '0';

    -- EX1: 3:1 forwarding (EX2 > MEM > RegFile with internal WB write-through bypass).
    ex_ctrl <= decode(id_ex.opcode);
    sel_a <= "10" when ex1_write_reg and ex1_rd = id_ex.a else
             "01" when ex2_write_reg and ex2_rd = id_ex.a else
             "00";
    with sel_a select operand_a <=
        ex1_value when "10",
        ex2_value when "01",
        read_a    when others;

    -- On SWAP beat 2 (id_ex.tail), id_ex.b holds Ra and ex1 holds beat 1 (masked out).
    -- Single 4:1 mux selects {id_ex.aux, ex1_value, ex2_value, read_b(with WB bypass)}.
    sel_b <= "00" when not ex_ctrl.use_b else
             "11" when (not id_ex.tail) and ex1_write_reg and ex1_rd = id_ex.b else
             "10" when ex2_write_reg and ex2_rd = id_ex.b else
             "01";
    with sel_b select alu_b <=
        id_ex.aux when "00",
        ex1_value when "11",
        ex2_value when "10",
        read_b    when others;
    sel <= ex_ctrl.alu_select;
    start_swap <= id_ex.valid and ex_ctrl.write_second and not id_ex.tail and not redirect;
    -- synthesis translate_off
    is_hw_irq  <= id_ex.valid and id_ex.opcode = OP_INT and id_ex.rd(1 downto 0) = "01";
    -- synthesis translate_on

    -- 32-bit stack pointer direction decode (HW IRQ reuses OP_INT pushing path).
    popping <= id_ex.opcode = OP_POP  or id_ex.opcode = OP_RTI  or id_ex.opcode = OP_RET;
    pushing <= id_ex.opcode = OP_PUSH or id_ex.opcode = OP_CALL or id_ex.opcode = OP_INT;

    -- EX2: Conditional branch resolution, tested-flag clear, and LDD/STD address add.
    branch_taken <= ex1_valid and (
        (ex1_act = EX_JZ and flags(0) = '1') or
        (ex1_act = EX_JN and flags(1) = '1') or
        (ex1_act = EX_JC and flags(2) = '1'));
    redirect <= ex1_valid and ex1_act(3) = '1' and (branch_taken /= ex_pred);

    flags_before_alu(0) <= '0' when ex1_valid and ex1_act = EX_JZ else flags(0);
    flags_before_alu(1) <= '0' when ex1_valid and ex1_act = EX_JN else flags(1);
    flags_before_alu(2) <= '0' when ex1_valid and ex1_act = EX_JC else flags(2);
    flags_before_alu(3) <= '0';

    interrupt_edge <= interrupt = '1' and interrupt_previous = '0';
    pipeline_empty <= not (if_valid or id_ex.valid or ex1_valid or ex2_valid or wb_valid);
    start_interrupt <= state = ST_RUN and not halted and not serial_pending
                       and interrupt_pending and pipeline_empty;
    completing_return <= state = ST_RUN and wb_valid and
                         (wb_act = ACT_RET or wb_act = ACT_RTI);

    -- Port B data/stack/vector interface: HW IRQ reuses OP_INT push path (zero write-data mux).
    ram_write_data <= ex2_value;
    data_address   <= ("0000000000" & unsigned(state(1 downto 0))) when state(2) = '0' else
                      mem_address;
    data_read <= '1' when reset = '0' and not halted and
                          (state(2) = '0' or (state = ST_RUN and ex2_rd_mem))
                     else '0';
    ram_write <= '1' when reset = '0' and not halted and state = ST_RUN and ex2_wr_mem
                     else '0';

    pc_sel <= "00" when state = ST_RESP or completing_return else
              "01" when redirect else
              "10" when issue_instruction and fetch_prediction else
              "11";
    -- In static mode (predict not-taken), a redirect target is always a 16-bit immediate.
    next_request(31 downto 16) <=
        ram_read_data(31 downto 16) when pc_sel = "00" else
        ex1_value(31 downto 16)     when pc_sel = "01" and DYNAMIC_PREDICTION else
        fetch_pc(31 downto 16)      when pc_sel = "11" else
        x"0000";
    with pc_sel select next_request(15 downto 0) <=
        ram_read_data(15 downto 0) when "00",
        ex1_value(15 downto 0)     when "01",
        instruction(17 downto 2)   when "10",
        fetch_pc(15 downto 0)      when others;
    ram_address <= unsigned(next_request(11 downto 0));
    collision <= ram_write = '1' and ram_address = data_address;
    want_fetch <= reset = '0' and not halted and not interrupt_edge and not interrupt_pending;
    resume_fetch <= want_fetch and (state = ST_RESP or completing_return);
    fetch_request <= want_fetch and state = ST_RUN and not collision and
        (redirect or (not serial_pending and not issue_serial and not load_stall and
                      not (issue_instruction and decode_opcode = OP_SWAP)));
    ram_read <= '1' when fetch_request or resume_fetch else '0';

    -- Control and architectural state (with synchronous reset & halt hold).
    ctrl_proc : process(clk_input)
    begin
        if rising_edge(clk_input) then
            if reset = '1' then
                state <= ST_BOOT;
                fetch_pc <= ZERO;
                stack_pointer <= x"00000FFF";
                flags <= "0000";
                saved_flags <= "0000";
                output_value <= ZERO;
                interrupt_pending <= false;
                interrupt_previous <= '0';
                serial_pending <= false;
                halted <= false;
                if_valid <= false;
                id_ex.valid <= false;
                id_ex.tail <= false;
                ex1_valid <= false;
                ex1_write_reg <= false;
                ex1_rd_mem <= false;
                ex1_wr_mem <= false;
                ex2_valid <= false;
                ex2_write_reg <= false;
                ex2_rd_mem <= false;
                ex2_wr_mem <= false;
                wb_valid <= false;
                wb_write_reg <= false;
                wb_rd_mem <= false;
                -- synthesis translate_off
                ex1_swap_head <= false;
                ex2_swap_head <= false;
                wb_swap_head <= false;
                -- synthesis translate_on
            elsif not halted then
                interrupt_previous <= interrupt;
                if interrupt_edge then interrupt_pending <= true; end if;

                fetch_pc <= std_logic_vector(unsigned(next_request) + unsigned'(0 => ram_read));
                if ram_read = '1' then
                    if_valid <= true;
                elsif redirect or (issue_instruction and fetch_prediction) or
                      completing_return or state = ST_RESP or not load_stall then
                    if_valid <= false;
                end if;

                if state(2) = '0' then
                    state <= ST_RESP;
                elsif state = ST_RESP then
                    state <= ST_RUN;
                end if;

                -- Pipeline is guaranteed empty whenever state /= ST_RUN, so pipeline control
                -- registers share the single 'not halted' enable domain with fetch_pc/flags.
                id_ex.valid <= issue_instruction or start_swap or start_interrupt;
                id_ex.tail  <= start_swap;

                if redirect then serial_pending <= false;
                elsif issue_serial or start_interrupt then serial_pending <= true;
                end if;
                if start_interrupt then
                    interrupt_pending <= interrupt_edge;
                end if;

                ex1_valid     <= id_ex.valid and not redirect;
                ex1_write_reg <= id_ex.valid and not redirect and ex_ctrl.write_first;
                ex1_rd_mem    <= id_ex.valid and not redirect and ex_ctrl.read_memory;
                ex1_wr_mem    <= id_ex.valid and not redirect and ex_ctrl.write_memory;

                flags <= flags_before_alu;
                if id_ex.valid and not redirect then
                    if ex_ctrl.update_flags then
                        flags <= '0' & alu_c & alu_n & alu_z;
                    elsif id_ex.opcode = OP_SETC then
                        flags(2) <= '1';
                    end if;
                    if popping then
                        stack_pointer <= std_logic_vector(unsigned(stack_pointer) + 1);
                    elsif pushing then
                        stack_pointer <= std_logic_vector(unsigned(stack_pointer) - 1);
                    end if;
                end if;

                ex2_valid     <= ex1_valid;
                ex2_write_reg <= ex1_write_reg;
                ex2_rd_mem    <= ex1_rd_mem;
                ex2_wr_mem    <= ex1_wr_mem;

                wb_valid     <= ex2_valid;
                wb_write_reg <= ex2_write_reg;
                wb_rd_mem    <= ex2_rd_mem;

                -- synthesis translate_off
                ex1_swap_head <= start_swap or is_hw_irq;
                ex2_swap_head <= ex1_swap_head;
                wb_swap_head  <= ex2_swap_head;
                -- synthesis translate_on

                if wb_valid then
                    if wb_act = ACT_OUT then
                        output_value <= wb_data;
                    elsif wb_act = ACT_RET or wb_act = ACT_RTI then
                        serial_pending <= false;
                        if wb_act = ACT_RTI then flags <= saved_flags; end if;
                    elsif wb_act = ACT_HLT then
                        halted <= true;
                    elsif wb_act(2) = '1' then
                        saved_flags <= flags;
                        serial_pending <= false;
                        state <= '0' & wb_act(1 downto 0);
                    end if;
                end if;
            end if;
        end if;
    end process;

    -- Pure datapath pipeline registers (no sclr / no halt-ena for dense ALM packing).
    data_proc : process(clk_input)
        variable next_ex1_act : ex_act_t;
    begin
        if rising_edge(clk_input) then
            if start_swap then
                id_ex.b <= id_ex.a;
            elsif start_interrupt then
                id_ex.opcode <= OP_INT;
                id_ex.rd <= ST_EXT;
                id_ex.prediction <= false;
            elsif issue_instruction then
                id_ex.opcode <= decode_opcode;
                id_ex.a <= source_a;
                id_ex.b <= source_b;
                if decode_opcode = OP_INT then
                    id_ex.rd <= "01" & instruction(2);
                else
                    id_ex.rd <= instruction(26 downto 24);
                end if;
                id_ex.prediction <= (dynamic_taken = '1');
            end if;
            -- id_ex.aux is consumed only on the immediately following valid EX1 beat
            -- (SWAP beat 2 uses id_ex.b and read_b/forwarding, never id_ex.aux).
            id_ex.aux <= auxiliary;

            -- IN.PORT was captured into id_ex.aux on ID->EX1 and passes through ALU.
            ex1_value <= alu_result;
            if start_swap then ex1_rd <= id_ex.a; else ex1_rd <= id_ex.rd; end if;
            ex_pred <= id_ex.prediction;

            case id_ex.opcode is
                when OP_OUT => next_ex1_act := '0' & ACT_OUT;
                when OP_RET => next_ex1_act := '0' & ACT_RET;
                when OP_RTI => next_ex1_act := '0' & ACT_RTI;
                when OP_INT => next_ex1_act := "01" & id_ex.rd(1 downto 0);
                when OP_HLT => next_ex1_act := '0' & ACT_HLT;
                when OP_JZ  => next_ex1_act := EX_JZ;
                when OP_JN  => next_ex1_act := EX_JN;
                when OP_JC  => next_ex1_act := EX_JC;
                when others => next_ex1_act := '0' & ACT_NONE;
            end case;
            ex1_act <= next_ex1_act;

            -- Register 12-bit address operands across EX1->EX2; sum occurs in EX2
            -- (LDD/STD: Ra + offset; POP/RET/RTI: SP + 1; PUSH/CALL/INT: SP + 0).
            if id_ex.opcode = OP_LDD or id_ex.opcode = OP_STD then
                address_base <= unsigned(operand_a(11 downto 0));
                address_offset <= unsigned(id_ex.aux(11 downto 0));
            else
                address_base <= unsigned(stack_pointer(11 downto 0));
                address_offset <= (others => '0');
                if popping then
                    address_offset(0) <= '1';
                end if;
            end if;

            ex2_value   <= ex1_value;
            ex2_rd      <= ex1_rd;
            if ex1_act(3) = '1' then ex2_act <= ACT_NONE; else ex2_act <= ex1_act(2 downto 0); end if;
            mem_address <= address_base + address_offset;

            wb_value <= ex2_value;
            wb_rd    <= ex2_rd;
            wb_act   <= ex2_act;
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
                    if issue_instruction and decode_opcode = OP_HLT then
                        halt_cycle := request_cycle;
                    end if;
                    if (fetch_request or resume_fetch) then
                        request_cycle := integer(cycles) - 1;
                    end if;
                    cycles := cycles + 1;
                    if state = ST_RUN then
                        if redirect then
                            redirects := redirects + 1;
                        elsif load_stall then
                            load_stalls := load_stalls + 1;
                        end if;
                        if data_access then
                            port_conflicts := port_conflicts + 1;
                        end if;
                        if mem_wb.valid and not mem_wb.swap_head then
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
