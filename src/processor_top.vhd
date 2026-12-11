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
    subtype flags_t is std_logic_vector(3 downto 0);
    constant ZERO_WORD : word_t := (others => '0');
    constant RESET_SP : word_t := x"00000FFF";
    constant FLAG_Z : natural := 0;
    constant FLAG_N : natural := 1;
    constant FLAG_C : natural := 2;

    type fetch_tag_t is record
        valid : boolean;
        pc, sampled_input : word_t;
    end record;
    constant EMPTY_TAG : fetch_tag_t := (false, ZERO_WORD, ZERO_WORD);

    type destination_t is record
        enabled : boolean;
        index : register_t;
        value : word_t;
    end record;
    constant NO_DESTINATION : destination_t := (false, "000", ZERO_WORD);

    type decode_stage_t is record
        valid, predicted_taken : boolean;
        opcode : opcode_t;
        control : control_t;
        pc, immediate, sampled_input, a, b : word_t;
        source_a, source_b, dest_a, dest_b : register_t;
    end record;
    constant EMPTY_DECODE : decode_stage_t := (
        false, false, OP_NOP, decode(OP_NOP), ZERO_WORD, ZERO_WORD,
        ZERO_WORD, ZERO_WORD, ZERO_WORD, "000", "000", "000", "000"
    );

    type execute_stage_t is record
        valid, predicted_taken, read_memory, write_memory : boolean;
        opcode : opcode_t;
        pc, immediate, base, stack_address, store_value : word_t;
        first, second : destination_t;
    end record;
    constant EMPTY_EXECUTE : execute_stage_t := (
        false, false, false, false, OP_NOP, ZERO_WORD, ZERO_WORD,
        ZERO_WORD, ZERO_WORD, ZERO_WORD, NO_DESTINATION, NO_DESTINATION
    );

    type writeback_stage_t is record
        valid, read_memory : boolean;
        opcode : opcode_t;
        vector_index : std_logic;
        first, second : destination_t;
    end record;
    constant EMPTY_WRITEBACK : writeback_stage_t := (
        false, false, OP_NOP, '0', NO_DESTINATION, NO_DESTINATION
    );

    type memory_stage_t is record
        wb : writeback_stage_t;
        write_memory : boolean;
        address, store_value : word_t;
    end record;
    constant EMPTY_MEMORY : memory_stage_t := (EMPTY_WRITEBACK, false, ZERO_WORD, ZERO_WORD);

    type run_state_t is (boot_request, vector_response, running, external_vector, software_vector);

    signal state : run_state_t := boot_request;
    signal fetch_pc : word_t := ZERO_WORD;
    signal stack_pointer : word_t := RESET_SP;
    signal flags, saved_flags : flags_t := (others => '0');
    signal halted, serial_pending : boolean := false;
    signal interrupt_previous : std_logic := '0';
    signal interrupt_pending : boolean := false;
    signal software_index : std_logic := '0';
    signal output_value : word_t := ZERO_WORD;

    signal if_id_tag, held_tag, decode_tag : fetch_tag_t := EMPTY_TAG;
    signal held_instruction, instruction : word_t := ZERO_WORD;
    signal id_ex : decode_stage_t := EMPTY_DECODE;
    signal ex1_ex2 : execute_stage_t := EMPTY_EXECUTE;
    signal ex2_mem : memory_stage_t := EMPTY_MEMORY;
    signal mem_wb : writeback_stage_t := EMPTY_WRITEBACK;
    signal execute_next : execute_stage_t;
    signal memory_next : memory_stage_t;
    signal pop_address : word_t;

    signal read_register_a, read_register_b : word_t;
    signal source_a, source_b : register_t := "000";
    signal decode_opcode : opcode_t;
    signal decode_controls : control_t;
    signal decode_immediate : word_t;
    signal register_enable_a, register_enable_b : std_logic;
    signal wb_first : destination_t;
    signal load_stall, issue_instruction, issue_serial : boolean;
    signal needs_extension, extension_request, extension_response : boolean := false;
    signal fetch_request, resume_fetch, completing_return : boolean;
    signal interrupt_edge, start_interrupt : boolean;
    signal pipeline_empty, data_access : boolean;
    signal next_request, redirect_address : word_t;
    signal branch_taken, redirect, fetch_prediction : boolean;
    signal conditional_in_fetch, update_predictor, actual_taken, dynamic_taken : std_logic;

    signal operand_a, operand_b, alu_b, alu_result : word_t;
    signal alu_z, alu_n, alu_c : std_logic;
    signal flags_before_alu : flags_t;
    signal ram_address : unsigned(11 downto 0);
    signal ram_read, ram_write : std_logic;
    signal ram_write_data, ram_read_data : word_t;

    function increment(value : word_t) return word_t is
    begin
        return std_logic_vector(unsigned(value) + 1);
    end function;

    function bypass(index : register_t; original : word_t;
                    first, second : destination_t) return word_t is
    begin
        if second.enabled and second.index = index then
            return second.value;
        elsif first.enabled and first.index = index then
            return first.value;
        end if;
        return original;
    end function;

    function uses_load(decoded : control_t; a, b : register_t;
                       load : boolean; dest : register_t) return boolean is
    begin
        return load and ((decoded.use_a and a = dest) or (decoded.use_b and b = dest));
    end function;
begin
    output_port <= output_value;
    -- An asserted reset must be able to pass through an external clock gate.
    clk_enable <= '0' when halted and reset = '0' else '1';

    memory : entity work.unified_memory
        generic map (MEMORY_FILE => MEMORY_FILE)
        port map (clk_input, ram_address, ram_read, ram_write, ram_write_data, ram_read_data);

    regfile : entity work.register_file
        port map (
            clk_input, reset, source_a, source_b, wb_first.index, mem_wb.second.index,
            register_enable_a, register_enable_b, wb_first.value, mem_wb.second.value,
            read_register_a, read_register_b
        );

    alu_inst : entity work.alu
        port map (operand_a, alu_b, id_ex.control.alu_select, flags_before_alu(FLAG_C),
                  alu_result, alu_z, alu_n, alu_c);

    dynamic_predictor : if DYNAMIC_PREDICTION generate
        predictor : entity work.branch_predictor
            port map (clk_input, reset, conditional_in_fetch,
                      update_predictor, actual_taken, dynamic_taken);
    end generate;
    static_predictor : if not DYNAMIC_PREDICTION generate
        dynamic_taken <= '0';
    end generate;

    -- IF/ID: a tag identifies the synchronous response in the RAM output register.
    -- One hold register retains either a stalled instruction or a two-word shift header.
    decode_tag <= held_tag when held_tag.valid else if_id_tag;
    instruction <= held_instruction(31 downto 18) & ram_read_data(15 downto 0) & "00"
                   when extension_response else held_instruction when held_tag.valid else
                   ram_read_data when if_id_tag.valid else ZERO_WORD;
    decode_opcode <= instruction(31 downto 27);
    decode_controls <= decode(decode_opcode);
    source_a <= instruction(23 downto 21);
    source_b <= instruction(20 downto 18);
    decode_immediate <= std_logic_vector(resize(signed(instruction(17 downto 2)), 32))
        when decode_opcode = OP_IADD or decode_opcode = OP_LDD or decode_opcode = OP_STD
        else std_logic_vector(resize(unsigned(instruction(17 downto 2)), 32));
    conditional_in_fetch <= '1' when decode_tag.valid and conditional_branch(decode_opcode) else '0';
    fetch_prediction <= decode_opcode = OP_JMP or decode_opcode = OP_CALL or dynamic_taken = '1';

    -- A load's value first becomes forwardable in WB. A consumer can enter EX1
    -- at the same edge at which the producer's MEM request completes.
    needs_extension <= decode_tag.valid and instruction(0) = '1'
        and (decode_opcode = OP_SHL or decode_opcode = OP_SHR);
    load_stall <= decode_tag.valid and not needs_extension and
        (uses_load(decode_controls, source_a, source_b,
                   id_ex.valid and id_ex.control.read_memory and id_ex.control.write_first, id_ex.dest_a)
         or uses_load(decode_controls, source_a, source_b,
                      ex1_ex2.valid and ex1_ex2.read_memory and ex1_ex2.first.enabled, ex1_ex2.first.index));
    issue_instruction <= state = running and decode_tag.valid and not needs_extension and not load_stall
        and not redirect and not serial_pending and not halted;
    issue_serial <= issue_instruction and serial_instruction(decode_opcode);

    -- The RAM read result and MEM/WB controls are registered at the same edge.
    wb_first <= (mem_wb.first.enabled, mem_wb.first.index, ram_read_data)
        when mem_wb.read_memory and mem_wb.first.enabled else mem_wb.first;
    register_enable_a <= '1' when mem_wb.valid and wb_first.enabled and not halted else '0';
    register_enable_b <= '1' when mem_wb.valid and mem_wb.second.enabled and not halted else '0';

    -- EX1: newest eligible producer wins. Decode separately bypasses the value
    -- that writes the register file on the very edge when ID/EX samples operands.
    operand_a <= bypass(id_ex.source_a,
        bypass(id_ex.source_a, bypass(id_ex.source_a, id_ex.a, wb_first, mem_wb.second),
               ex2_mem.wb.first, ex2_mem.wb.second), ex1_ex2.first, ex1_ex2.second);
    operand_b <= bypass(id_ex.source_b,
        bypass(id_ex.source_b, bypass(id_ex.source_b, id_ex.b, wb_first, mem_wb.second),
               ex2_mem.wb.first, ex2_mem.wb.second), ex1_ex2.first, ex1_ex2.second);
    alu_b <= id_ex.immediate when id_ex.control.immediate_b else operand_b;

    -- EX2 resolves branches against flags left by older instructions.
    branch_taken <= ex1_ex2.valid and (
        ex1_ex2.opcode = OP_JMP or ex1_ex2.opcode = OP_CALL
        or (ex1_ex2.opcode = OP_JZ and flags(FLAG_Z) = '1')
        or (ex1_ex2.opcode = OP_JN and flags(FLAG_N) = '1')
        or (ex1_ex2.opcode = OP_JC and flags(FLAG_C) = '1'));
    redirect <= ex1_ex2.valid and
        (conditional_branch(ex1_ex2.opcode) or ex1_ex2.opcode = OP_JMP or ex1_ex2.opcode = OP_CALL)
        and (branch_taken /= ex1_ex2.predicted_taken);
    redirect_address <= ex1_ex2.immediate when branch_taken else increment(ex1_ex2.pc);
    update_predictor <= '1' when ex1_ex2.valid and conditional_branch(ex1_ex2.opcode) else '0';
    actual_taken <= '1' when branch_taken else '0';

    process (flags, branch_taken, ex1_ex2.opcode)
        variable next_flags : flags_t;
    begin
        next_flags := flags;
        if branch_taken then
            case ex1_ex2.opcode is
                when OP_JZ => next_flags(FLAG_Z) := '0';
                when OP_JN => next_flags(FLAG_N) := '0';
                when OP_JC => next_flags(FLAG_C) := '0';
                when others => null;
            end case;
        end if;
        flags_before_alu <= next_flags;
    end process;

    next_request <= ram_read_data when resume_fetch else
                    redirect_address when redirect else
                    decode_immediate when issue_instruction and fetch_prediction else fetch_pc;
    data_access <= ex2_mem.wb.valid and (ex2_mem.wb.read_memory or ex2_mem.write_memory);
    interrupt_edge <= interrupt = '1' and interrupt_previous = '0';
    pipeline_empty <= not (if_id_tag.valid or held_tag.valid or id_ex.valid
                           or ex1_ex2.valid or ex2_mem.wb.valid or mem_wb.valid);
    start_interrupt <= state = running and not halted and not serial_pending
        and interrupt_pending and pipeline_empty;
    -- A stall belonging to the flushed path cannot delay a corrected request.
    fetch_request <= state = running and not halted and not data_access
        and (redirect or not load_stall)
        and ((not interrupt_pending and not interrupt_edge) or (needs_extension and not redirect))
        and not issue_serial
        and (not serial_pending or redirect);
    extension_request <= fetch_request and needs_extension and not redirect;

    -- RAM Q already holds the new PC during vector response or return WB.
    -- Submit the first instruction read on that edge when no IRQ is waiting.
    completing_return <= state = running and mem_wb.valid
        and (mem_wb.opcode = OP_RET or mem_wb.opcode = OP_RTI);
    resume_fetch <= (state = vector_response or completing_return)
        and not interrupt_pending and not interrupt_edge;

    -- Shared port priority: boot/vector accesses, interrupt push, MEM, then Fetch.
    ram_port : process (reset, halted, state, software_index, start_interrupt,
                        stack_pointer, fetch_pc, data_access, ex2_mem, fetch_request,
                        resume_fetch, next_request)
    begin
        ram_address <= (others => '0');
        ram_read <= '0';
        ram_write <= '0';
        ram_write_data <= ZERO_WORD;
        if reset = '0' and not halted then
            case state is
                when boot_request =>
                    ram_read <= '1';
                when external_vector =>
                    ram_read <= '1';
                    ram_address <= to_unsigned(1, ram_address'length);
                when software_vector =>
                    ram_read <= '1';
                    ram_address <= to_unsigned(2, ram_address'length);
                    ram_address(0) <= software_index;
                when running =>
                    if start_interrupt then
                        ram_write <= '1';
                        ram_address <= unsigned(stack_pointer(11 downto 0));
                        ram_write_data <= fetch_pc;
                    elsif data_access then
                        if ex2_mem.wb.read_memory then
                            ram_read <= '1';
                        else
                            ram_write <= '1';
                        end if;
                        ram_address <= unsigned(ex2_mem.address(11 downto 0));
                        ram_write_data <= ex2_mem.store_value;
                    elsif fetch_request or resume_fetch then
                        ram_read <= '1';
                        ram_address <= unsigned(next_request(11 downto 0));
                    end if;
                when vector_response =>
                    if resume_fetch then
                        ram_read <= '1';
                        ram_address <= unsigned(next_request(11 downto 0));
                    end if;
            end case;
        end if;
    end process;

    -- EX1 produces destination packets, effective-address inputs and store data.
    -- Invalid and wrong-path instructions are converted into bubbles here.
    pop_address <= increment(stack_pointer);
    execute_one : process (id_ex, redirect, operand_a, operand_b, alu_result,
                           stack_pointer, pop_address)
        variable result : execute_stage_t;
    begin
        result := EMPTY_EXECUTE;
        if id_ex.valid and not redirect then
            result := (
                valid => true, predicted_taken => id_ex.predicted_taken,
                read_memory => id_ex.control.read_memory, write_memory => id_ex.control.write_memory,
                opcode => id_ex.opcode, pc => id_ex.pc, immediate => id_ex.immediate,
                base => operand_a, stack_address => stack_pointer, store_value => operand_b,
                first => (id_ex.control.write_first, id_ex.dest_a, alu_result),
                second => NO_DESTINATION
            );
            case id_ex.opcode is
                when OP_IN =>
                    result.first.value := id_ex.sampled_input;
                when OP_OUT =>
                    result.first.value := operand_b;
                when OP_SWAP =>
                    result.first.value := operand_a;
                    result.second := (id_ex.control.write_second, id_ex.dest_b, operand_b);
                when OP_CALL | OP_INT =>
                    result.store_value := increment(id_ex.pc);
                when OP_POP | OP_RET | OP_RTI =>
                    result.stack_address := pop_address;
                when others => null;
            end case;
        end if;
        execute_next <= result;
    end process;

    -- EX2 resolves branches above and selects the address carried into MEM.
    execute_two : process (ex1_ex2)
        variable result : memory_stage_t;
    begin
        result := EMPTY_MEMORY;
        if ex1_ex2.valid then
            result.wb := (true, ex1_ex2.read_memory, ex1_ex2.opcode,
                          ex1_ex2.immediate(0), ex1_ex2.first, ex1_ex2.second);
            result.write_memory := ex1_ex2.write_memory;
            result.store_value := ex1_ex2.store_value;
            result.address := ex1_ex2.stack_address;
            if ex1_ex2.opcode = OP_LDD or ex1_ex2.opcode = OP_STD then
                result.address := std_logic_vector(unsigned(ex1_ex2.base) + unsigned(ex1_ex2.immediate));
            end if;
        end if;
        memory_next <= result;
    end process;

    advance_pipeline : process (clk_input)
    begin
        if rising_edge(clk_input) then
            if reset = '1' then
                state <= boot_request;
                fetch_pc <= ZERO_WORD;
                stack_pointer <= RESET_SP;
                flags <= (others => '0');
                saved_flags <= (others => '0');
                halted <= false;
                serial_pending <= false;
                interrupt_previous <= '0';
                interrupt_pending <= false;
                software_index <= '0';
                output_value <= ZERO_WORD;
                if_id_tag <= EMPTY_TAG;
                held_tag <= EMPTY_TAG;
                held_instruction <= ZERO_WORD;
                extension_response <= false;
                id_ex <= EMPTY_DECODE;
                ex1_ex2 <= EMPTY_EXECUTE;
                ex2_mem <= EMPTY_MEMORY;
                mem_wb <= EMPTY_WRITEBACK;
            elsif not halted then
                interrupt_previous <= interrupt;
                if interrupt_edge then
                    interrupt_pending <= true;
                end if;

                case state is
                    when boot_request | external_vector | software_vector =>
                        state <= vector_response;
                    when vector_response =>
                        state <= running;
                    when running =>
                        extension_response <= extension_request;

                        if redirect or issue_instruction then
                            held_tag <= EMPTY_TAG;
                        elsif (load_stall or needs_extension) and (if_id_tag.valid or extension_response) then
                            held_tag <= decode_tag;
                            held_instruction <= instruction;
                        end if;

                        id_ex <= EMPTY_DECODE;
                        if issue_instruction then
                            id_ex <= (
                                true, fetch_prediction, decode_opcode, decode_controls,
                                decode_tag.pc, decode_immediate, decode_tag.sampled_input,
                                bypass(source_a, read_register_a, wb_first, mem_wb.second),
                                bypass(source_b, read_register_b, wb_first, mem_wb.second),
                                source_a, source_b, instruction(26 downto 24), source_a
                            );
                        end if;
                        if redirect then
                            serial_pending <= false;
                        elsif issue_serial then
                            serial_pending <= true;
                        end if;

                        -- An older branch's flag clear is visible to the younger ALU.
                        flags <= flags_before_alu;
                        if execute_next.valid then
                            if id_ex.control.update_flags then
                                flags <= '0' & alu_c & alu_n & alu_z;
                            elsif id_ex.opcode = OP_SETC then
                                flags(FLAG_C) <= '1';
                            end if;
                            case id_ex.opcode is
                                when OP_PUSH | OP_CALL | OP_INT =>
                                    stack_pointer <= std_logic_vector(unsigned(stack_pointer) - 1);
                                when OP_POP | OP_RET | OP_RTI =>
                                    stack_pointer <= pop_address;
                                when others => null;
                            end case;
                        end if;
                        ex1_ex2 <= execute_next;
                        ex2_mem <= memory_next;
                        mem_wb <= ex2_mem.wb;

                        if mem_wb.valid then
                            case mem_wb.opcode is
                                when OP_OUT =>
                                    output_value <= mem_wb.first.value;
                                when OP_RET | OP_RTI =>
                                    serial_pending <= false;
                                    if mem_wb.opcode = OP_RTI then
                                        flags <= saved_flags;
                                    end if;
                                when OP_INT =>
                                    saved_flags <= flags;
                                    software_index <= mem_wb.vector_index;
                                    serial_pending <= false;
                                    state <= software_vector;
                                when OP_HLT =>
                                    halted <= true;
                                when others => null;
                            end case;
                        end if;

                        if start_interrupt then
                            saved_flags <= flags;
                            stack_pointer <= std_logic_vector(unsigned(stack_pointer) - 1);
                            interrupt_pending <= interrupt_edge;
                            state <= external_vector;
                        end if;
                end case;

                -- Tag only accepted instruction reads. An extension has its own tag.
                if_id_tag <= EMPTY_TAG;
                if (fetch_request or resume_fetch) and not extension_request then
                    if_id_tag <= (true, next_request, input_port);
                end if;
                if fetch_request or resume_fetch then
                    fetch_pc <= increment(next_request);
                elsif state = vector_response or completing_return then
                    fetch_pc <= ram_read_data;
                elsif state = running and (redirect or (issue_instruction and fetch_prediction)) then
                    -- Keep the resolved/predicted request pending while RAM is busy.
                    fetch_pc <= next_request;
                end if;
            end if;
        end if;
    end process;

    -- synthesis translate_off
    measure_execution : if REPORT_PERFORMANCE generate
        process (clk_input)
            variable cycles, retired : natural := 0;
            variable load_stalls, port_conflicts, redirects : natural := 0;
        begin
            if rising_edge(clk_input) then
                if reset = '1' then
                    cycles := 0;
                    retired := 0;
                    load_stalls := 0;
                    port_conflicts := 0;
                    redirects := 0;
                elsif not halted then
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
                        if mem_wb.valid then
                            retired := retired + 1;
                            if mem_wb.opcode = OP_HLT then
                                report "PERF cycles=" & integer'image(cycles) &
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
