    -- Passive observer in the simulation copy only. A RAM request is accepted
    -- one rising edge after the address is driven. First post-reset edge = 0.
    process(clk_input)
        variable edge, count, last_fetch, halt_fetch : integer := 0;
        variable halt_pc : word_t;
    begin
        if rising_edge(clk_input) then
            if reset = '1' then
                count := 0;
                edge := 0;
                last_fetch := -1;
                halt_fetch := -1;
            elsif not halted then
                if issue_instruction and decode_opcode = OP_HLT then
                    halt_fetch := last_fetch;
                    halt_pc := std_logic_vector(unsigned(fetch_pc)-1);
                end if;
                if (fetch_request or resume_fetch) then
                    last_fetch := edge - 1;
                    assert ram_read='1' and ram_address=unsigned(next_request(11 downto 0))
                        report "Invalid fetch" severity failure;
                end if;
                if mem_wb.valid and not mem_wb.swap_head and not servicing_irq then
                    if mem_wb.opcode = OP_HLT then
                        report "TA_HALT " & to_hstring(halt_pc) & " " & integer'image(halt_fetch)
                            & " " & integer'image(count) & " " & to_hstring(flags)
                            & " " & to_hstring(stack_pointer) & " " & to_hstring(output_value);
                    else
                        count := count + 1;
                        if mem_wb.opcode = OP_OUT then
                            report "TA_OUT " & to_hstring(mem_wb.value);
                        end if;
                    end if;
                end if;
                edge := edge + 1;
            else
                assert ram_write='0' and ram_read='0' and register_enable_a='0'
                    report "Access during HLT" severity failure;
            end if;
        end if;
    end process;
