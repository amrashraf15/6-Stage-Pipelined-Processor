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
    subtype half_t is std_logic_vector(15 downto 0);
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

    constant ACT_NONE   : act_t := "000";
    constant ACT_OUT    : act_t := "001";
    constant ACT_RET    : act_t := "010";
    constant ACT_RTI    : act_t := "011";
    constant ACT_INT0   : act_t := "100";
    constant ACT_INT1   : act_t := "101";
    constant ACT_HLT    : act_t := "110";
    constant ACT_IN_IRQ : act_t := "111"; -- write_reg=true => IN, write_reg=false => HW IRQ

    constant EX_JZ : ex_act_t := "1000";
    constant EX_JN : ex_act_t := "1001";
    constant EX_JC : ex_act_t := "1010";

    signal state : state_t := ST_BOOT;

    -- sp_n = not sp so reset is 0x000 (uses dedicated Cyclone V hardware sclr).
    signal pc, next_pc, sp_n, sp : addr_t := (others => '0');
    signal fetch_pc, next_request, stack_pointer, output_value : word_t := ZERO;
    signal flags, saved_flags, flags_before_alu : flags_t := "0000";
    signal halted, serial_pending, interrupt_pending : boolean := false;
    signal interrupt_previous : std_logic := '0';
    signal interrupt_edge, pipeline_empty, start_interrupt : boolean;
    signal resume_fetch, completing_return, fetch_request, want_fetch, collision : boolean;
    signal ram_address, data_address : addr_t;
    signal ram_read, data_read, ram_write, register_enable_a : std_logic;
    signal ram_write_data, ram_read_data, instruction : word_t;
    signal data_access : boolean;
    signal conditional_in_fetch, update_predictor, actual_taken, dynamic_taken : std_logic;

    signal if_valid : boolean := false;
    signal decode_opcode : opcode_t;
    signal decode_controls : control_t;
    signal decode_rd, source_a, source_b : register_t;
    signal fetch_prediction, load_stall, issue_instruction, issue_serial : boolean;
    signal id_is_load, id_is_alu_wr, id_is_multi_wr, ex_is_load, ex1_is_load, ex1_alu_wr : boolean;
    signal id_multi_shift, shift_continue, shift_stall_fetch, is_hw_irq : boolean;
    signal shl_step1, use_b_eff, aux_pc_op, load_pc_aux : boolean;
    signal branch_taken, redirect, popping, pushing, start_swap, is_ld_st : boolean;
    signal reg_we_int, hit_a, hit_b : boolean;
    signal reg_waddr : register_t;

    type decode_t is record
        valid, prediction, tail : boolean;
        opcode : opcode_t;
        a, b, rd : register_t;
        aux : half_t;
    end record;
    type packet_t is record
        valid, write_reg, rd_mem, wr_mem, swap_head : boolean;
        opcode : opcode_t;
        rd : register_t;
        value : word_t;
    end record;

    signal id_ex : decode_t := (false, false, false, OP_NOP, "000", "000", "000", (others => '0'));

    -- Separate control/data signals so pure pipeline data FFs need no sclr/ena.
    -- ALU results commit to regfile at EX2->MEM; loads/IN commit at WB (mutually exclusive),
    -- eliminating wb_value (32 FFs) and collapsing forwarding to a single tap (reg_wdata).
    signal ex1_valid, ex1_write_reg, ex1_rd_mem, ex1_wr_mem, ex1_swap_head : boolean := false;
    signal ex1_rd : register_t := "000";
    signal ex1_value : word_t := ZERO;
    signal ex1_act : ex_act_t := (others => '0');
    signal ex_pred : boolean := false;

    signal ex2_valid, ex2_write_reg, ex2_rd_mem, ex2_wr_mem, ex2_swap_head : boolean := false;
    signal ex2_rd : register_t := "000";
    signal ex2_value : word_t := ZERO;
    signal ex2_act : act_t := ACT_NONE;

    signal wb_valid, wb_write_reg, wb_swap_head : boolean := false;
    signal wb_rd : register_t := "000";
    signal wb_act : act_t := ACT_NONE;
    signal wb_opcode : opcode_t;
    signal mem_wb : packet_t;

    signal ex1_addr, mem_address : addr_t := (others => '0');
    signal addr_in_a, addr_in_b, addr_sum : addr_t;
    signal ex_ctrl : control_t;
    signal read_a, read_b, operand_a, operand_b, alu_b, alu_result, reg_wdata : word_t;
    signal wb_sel : std_logic_vector(1 downto 0);
    signal aux_sign : std_logic;
    signal alu_z, alu_n, alu_c : std_logic;
    signal sel : std_logic_vector(2 downto 0);

    function depends(ctrl : control_t; a, b, d : register_t) return boolean is
    begin
        return (ctrl.use_a and a = d) or (ctrl.use_b and b = d);
    end function;
begin
    -- Architectural 32-bit aliases for simulation probes and upper-20 zero extension.
    sp            <= not sp_n;
    fetch_pc      <= x"00000" & std_logic_vector(pc);
    next_request  <= x"00000" & std_logic_vector(next_pc);
    stack_pointer <= x"00000" & std_logic_vector(sp);

    wb_opcode <= OP_OUT when wb_act = ACT_OUT else
                 OP_RET when wb_act = ACT_RET else
                 OP_RTI when wb_act = ACT_RTI else
                 OP_INT when wb_act = ACT_INT0 or wb_act = ACT_INT1 else
                 OP_HLT when wb_act = ACT_HLT else
                 OP_IN  when wb_act = ACT_IN_IRQ and wb_write_reg else
                 OP_NOP;

    mem_wb <= (
        valid     => wb_valid,
        write_reg => wb_write_reg,
        rd_mem    => false,
        wr_mem    => false,
        swap_head => wb_swap_head,
        opcode    => wb_opcode,
        rd        => wb_rd,
        value     => output_value
    );

    output_port <= output_value;
    clk_enable <= '0' when halted and reset = '0' else '1';

    memory : entity work.unified_memory
        generic map (MEMORY_FILE => MEMORY_FILE)
        port map (clk_input, data_address, data_read, ram_write, ram_write_data,
                  ram_read_data, ram_address, ram_read, instruction);
    regfile : entity work.register_file
        port map (clk_input, reset, id_ex.a, id_ex.b, reg_waddr, register_enable_a,
                  reg_wdata, read_a, read_b);
    alu_inst : entity work.alu
        generic map (N => 32, BARREL_SHIFT => false)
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
    decode_rd <= instruction(26 downto 24);
    source_a <= instruction(23 downto 21);
    source_b <= instruction(20 downto 18);
    fetch_prediction <= decode_opcode = OP_JMP or decode_opcode = OP_CALL or dynamic_taken = '1';

    -- Shifts by 0, 1, and >=32 complete in 1 cycle; counts 2..31 iterate 1 bit/cycle in EX1.
    id_multi_shift <= (decode_opcode = OP_SHL or decode_opcode = OP_SHR)
                      and instruction(17 downto 7) = "00000000000"
                      and instruction(6 downto 3) /= "0000";

    -- Interlock RAW, WAW, and RF write-port collisions between WB-writing loads/IN
    -- and EX2-writing ALU/SWAP/shift ops so ex1_alu_wr and wb_write_reg never collide.
    id_is_load     <= decode_controls.read_memory or decode_opcode = OP_IN;
    id_is_alu_wr   <= decode_controls.write_first and not id_is_load;
    id_is_multi_wr <= decode_opcode = OP_SWAP or id_multi_shift;
    ex_is_load     <= id_ex.valid and (ex_ctrl.read_memory or id_ex.opcode = OP_IN) and ex_ctrl.write_first;
    ex1_is_load    <= ex1_write_reg and (ex1_rd_mem or ex1_act = ('0' & ACT_IN_IRQ));
    ex1_alu_wr     <= ex1_write_reg and not ex1_rd_mem and ex1_act /= ('0' & ACT_IN_IRQ);

    load_stall <= if_valid and (
        (ex_is_load and (depends(decode_controls, source_a, source_b, id_ex.rd)
                         or (id_is_alu_wr and decode_rd = id_ex.rd)
                         or id_is_multi_wr)) or
        (ex1_is_load and (depends(decode_controls, source_a, source_b, ex1_rd)
                          or id_is_alu_wr)));

    issue_instruction <= state = ST_RUN and if_valid and not load_stall and not redirect
                         and not serial_pending and not halted;
    issue_serial <= issue_instruction and serial_instruction(decode_opcode);
    load_pc_aux <= start_interrupt or
                   (issue_instruction and (decode_opcode = OP_INT or decode_opcode = OP_CALL or dynamic_taken = '1'));

    -- Unified single writeback / forwarding channel (ex1_alu_wr and wb_write_reg are mutually exclusive).
    reg_we_int <= ex1_alu_wr or wb_write_reg;
    register_enable_a <= '1' when reg_we_int and not halted else '0';
    reg_waddr <= wb_rd when wb_write_reg else ex1_rd;
    wb_sel <= "10" when wb_write_reg and wb_act = ACT_IN_IRQ else
              "01" when wb_write_reg else
              "00";
    with wb_sel select reg_wdata <=
        input_port    when "10",
        ram_read_data when "01",
        ex1_value     when others;

    -- EX1: Single-tap bypass from reg_wdata (collapses 11:1/12:1 muxes down to 9:1/10:1).
    ex_ctrl <= decode(id_ex.opcode);
    hit_a <= reg_we_int and reg_waddr = id_ex.a;
    operand_a <= reg_wdata when hit_a else read_a;

    -- On SWAP beat 2 (id_ex.tail), id_ex.b holds Ra and ex1 holds beat 1 (masked out).
    hit_b <= (not id_ex.tail) and reg_we_int and reg_waddr = id_ex.b;
    operand_b <= reg_wdata when hit_b else read_b;

    shift_continue <= id_ex.valid and (id_ex.opcode = OP_SHL or id_ex.opcode = OP_SHR)
                      and not redirect
                      and id_ex.aux(15 downto 5) = "00000000000"
                      and id_ex.aux(4 downto 1) /= "0000";
    shift_stall_fetch <= shift_continue and id_ex.aux(4 downto 0) /= "00010";
    is_hw_irq <= id_ex.valid and id_ex.opcode = OP_INT and id_ex.aux(13) = '1';

    -- SHL-by-1 executes as ADD (A + A) by loading id_ex.b <= source_a on decode.
    shl_step1 <= (id_ex.opcode = OP_SHL)
                 and (id_ex.aux(15 downto 5) = "00000000000")
                 and (shift_continue or id_ex.aux(0) = '1');
    use_b_eff <= ex_ctrl.use_b or shl_step1;

    -- PC-carrying ops (CALL, INT/IRQ, predicted-taken branch) zero bits 15..12 in EX1.
    aux_pc_op <= id_ex.opcode = OP_INT or id_ex.opcode = OP_CALL or id_ex.prediction;
    aux_sign  <= id_ex.aux(15) when id_ex.opcode = OP_IADD else '0';

    alu_b(0)            <= operand_b(0)            when use_b_eff else
                           '1'                     when shift_continue else
                           id_ex.aux(0);
    alu_b(11 downto 1)  <= operand_b(11 downto 1)  when use_b_eff else id_ex.aux(11 downto 1);
    alu_b(15 downto 12) <= operand_b(15 downto 12) when use_b_eff else
                           "0000"                  when aux_pc_op else
                           id_ex.aux(15 downto 12);
    alu_b(31 downto 16) <= operand_b(31 downto 16) when use_b_eff else (others => aux_sign);

    sel <= "000" when shl_step1 else ex_ctrl.alu_select;
    start_swap <= id_ex.valid and ex_ctrl.write_second and not id_ex.tail and not redirect;

    -- Shared 12-bit adder for LDD/STD effective address and sp_n +/- 1 (mutually exclusive).
    is_ld_st <= id_ex.valid and (id_ex.opcode = OP_LDD or id_ex.opcode = OP_STD);
    popping  <= id_ex.opcode = OP_POP  or id_ex.opcode = OP_RTI  or id_ex.opcode = OP_RET;
    pushing  <= id_ex.opcode = OP_PUSH or id_ex.opcode = OP_CALL or id_ex.opcode = OP_INT;

    addr_in_a <= unsigned(operand_a(11 downto 0)) when is_ld_st else sp_n;
    addr_in_b <= unsigned(id_ex.aux(11 downto 0)) when is_ld_st else
                 (others => '1')                  when popping else
                 to_unsigned(1, 12);
    addr_sum  <= addr_in_a + addr_in_b;

    -- EX2: Conditional branch resolution & tested-flag clear.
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
    data_access <= ex2_rd_mem or ex2_wr_mem;

    -- Port B data/stack/vector interface: HW IRQ reuses OP_INT push path (zero write-data mux!).
    ram_write_data <= ex2_value;
    data_address   <= ("0000000000" & unsigned(state(1 downto 0))) when state(2) = '0' else
                      mem_address;
    data_read <= '1' when reset = '0' and not halted and
                          (state(2) = '0' or (state = ST_RUN and ex2_rd_mem))
                     else '0';
    ram_write <= '1' when reset = '0' and not halted and state = ST_RUN and ex2_wr_mem
                     else '0';

    next_pc <= unsigned(ram_read_data(11 downto 0)) when state = ST_RESP or completing_return else
               unsigned(ex1_value(11 downto 0))     when redirect else
               unsigned(instruction(13 downto 2))   when issue_instruction and fetch_prediction else
               pc;
    ram_address <= next_pc;
    collision <= ram_write = '1' and ram_address = data_address;
    want_fetch <= reset = '0' and not halted and not interrupt_edge and not interrupt_pending;
    resume_fetch <= want_fetch and (state = ST_RESP or completing_return);
    fetch_request <= want_fetch and state = ST_RUN and not collision and
        (redirect or (not serial_pending and not issue_serial and not load_stall and
                      not shift_stall_fetch and
                      not (issue_instruction and (decode_opcode = OP_SWAP or id_multi_shift))));
    ram_read <= '1' when fetch_request or resume_fetch else '0';

    -- Control and architectural state (with synchronous reset & halt hold).
    ctrl_proc : process(clk_input)
    begin
        if rising_edge(clk_input) then
            if reset = '1' then
                state <= ST_BOOT;
                pc <= (others => '0');
                sp_n <= (others => '0');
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
                ex1_swap_head <= false;
                ex2_valid <= false;
                ex2_write_reg <= false;
                ex2_rd_mem <= false;
                ex2_wr_mem <= false;
                ex2_swap_head <= false;
                wb_valid <= false;
                wb_write_reg <= false;
                wb_swap_head <= false;
            elsif not halted then
                interrupt_previous <= interrupt;
                if interrupt_edge then interrupt_pending <= true; end if;

                if ram_read = '1' then
                    pc <= next_pc + 1;
                    if_valid <= true;
                elsif redirect or (issue_instruction and fetch_prediction) or
                      completing_return or state = ST_RESP then
                    pc <= next_pc;
                    if_valid <= false;
                elsif not load_stall then
                    if_valid <= false;
                end if;

                if state(2) = '0' then
                    state <= ST_RESP;
                elsif state = ST_RESP then
                    state <= ST_RUN;
                else
                    id_ex.valid <= issue_instruction or start_swap or shift_continue or start_interrupt;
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
                    ex1_swap_head <= start_swap or shift_continue or is_hw_irq;

                    flags <= flags_before_alu;
                    if id_ex.valid and not redirect then
                        if ex_ctrl.update_flags then
                            flags <= '0' & alu_c & alu_n & alu_z;
                        elsif id_ex.opcode = OP_SETC then
                            flags(2) <= '1';
                        end if;
                        if pushing or popping then
                            sp_n <= addr_sum;
                        end if;
                    end if;

                    ex2_valid     <= ex1_valid;
                    ex2_write_reg <= ex1_is_load;
                    ex2_rd_mem    <= ex1_rd_mem;
                    ex2_wr_mem    <= ex1_wr_mem;
                    ex2_swap_head <= ex1_swap_head;

                    -- Latch OUT directly from ex2_value on MEM->WB so wb_value (32 FFs) is eliminated.
                    if ex2_valid and ex2_act = ACT_OUT then
                        output_value <= ex2_value;
                    end if;

                    wb_valid     <= ex2_valid;
                    wb_write_reg <= ex2_write_reg;
                    wb_swap_head <= ex2_swap_head;

                    if wb_valid then
                        case wb_act is
                            when ACT_RET | ACT_RTI =>
                                serial_pending <= false;
                                if wb_act = ACT_RTI then flags <= saved_flags; end if;
                            when ACT_INT0 =>
                                saved_flags <= flags;
                                serial_pending <= false;
                                state <= ST_SW0;
                            when ACT_INT1 =>
                                saved_flags <= flags;
                                serial_pending <= false;
                                state <= ST_SW1;
                            when ACT_IN_IRQ =>
                                if not wb_write_reg then
                                    saved_flags <= flags;
                                    serial_pending <= false;
                                    state <= ST_EXT;
                                end if;
                            when ACT_HLT =>
                                halted <= true;
                            when others => null;
                        end case;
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
            elsif shift_continue then
                id_ex.aux(4 downto 0) <= std_logic_vector(unsigned(id_ex.aux(4 downto 0)) - 1);
            elsif start_interrupt then
                id_ex.opcode <= OP_INT;
                id_ex.aux(11 downto 0) <= std_logic_vector(pc);
                id_ex.aux(13 downto 12) <= "10";
                id_ex.prediction <= false;
            elsif issue_instruction then
                id_ex.opcode <= decode_opcode;
                id_ex.a <= source_a;
                if decode_opcode = OP_SHL then
                    id_ex.b <= source_a;
                else
                    id_ex.b <= source_b;
                end if;
                id_ex.rd <= decode_rd;
                if load_pc_aux then
                    id_ex.aux(11 downto 0) <= std_logic_vector(pc);
                else
                    id_ex.aux(11 downto 0) <= instruction(13 downto 2);
                end if;
                if decode_opcode = OP_INT then
                    id_ex.aux(13 downto 12) <= '0' & instruction(2);
                else
                    id_ex.aux(13 downto 12) <= instruction(15 downto 14);
                end if;
                id_ex.aux(15 downto 14) <= instruction(17 downto 16);
                id_ex.prediction <= (dynamic_taken = '1');
            end if;

            ex1_value <= alu_result;
            if start_swap then ex1_rd <= id_ex.a; else ex1_rd <= id_ex.rd; end if;
            ex_pred <= id_ex.prediction;

            case id_ex.opcode is
                when OP_OUT => next_ex1_act := '0' & ACT_OUT;
                when OP_RET => next_ex1_act := '0' & ACT_RET;
                when OP_RTI => next_ex1_act := '0' & ACT_RTI;
                when OP_IN  => next_ex1_act := '0' & ACT_IN_IRQ;
                when OP_INT =>
                    if id_ex.aux(13) = '1' then next_ex1_act := '0' & ACT_IN_IRQ;
                    elsif id_ex.aux(12) = '1' then next_ex1_act := '0' & ACT_INT1;
                    else next_ex1_act := '0' & ACT_INT0; end if;
                when OP_HLT => next_ex1_act := '0' & ACT_HLT;
                when OP_JZ  => next_ex1_act := EX_JZ;
                when OP_JN  => next_ex1_act := EX_JN;
                when OP_JC  => next_ex1_act := EX_JC;
                when others => next_ex1_act := '0' & ACT_NONE;
            end case;
            ex1_act <= next_ex1_act;

            if pushing then
                ex1_addr <= not sp_n;
            elsif popping then
                ex1_addr <= not addr_sum;
            else
                ex1_addr <= addr_sum;
            end if;

            ex2_value   <= ex1_value;
            ex2_rd      <= ex1_rd;
            if ex1_act(3) = '1' then ex2_act <= ACT_NONE; else ex2_act <= ex1_act(2 downto 0); end if;
            mem_address <= ex1_addr;

            wb_rd  <= ex2_rd;
            wb_act <= ex2_act;
        end if;
    end process;

    -- synthesis translate_off
    check_wb_mutex : process (clk_input)
    begin
        if rising_edge(clk_input) then
            if reset = '0' and not halted then
                assert not (ex1_alu_wr and wb_write_reg)
                    report "RF write-port collision between EX2 ALU and WB load" severity failure;
            end if;
        end if;
    end process;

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
