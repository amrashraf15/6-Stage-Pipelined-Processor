library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
-- synthesis translate_off
use std.textio.all;
-- synthesis translate_on

entity unified_memory is
    generic (MEMORY_FILE : string := "testbench/programs/demo.mem");
    port (
        clk : in std_logic;
        address : in unsigned(11 downto 0);
        read_enable, write_enable : in std_logic;
        write_data : in std_logic_vector(31 downto 0);
        read_data : out std_logic_vector(31 downto 0) := (others => '0');
        fetch_address : in unsigned(11 downto 0);
        fetch_enable : in std_logic;
        fetch_data : out std_logic_vector(31 downto 0) := (others => '0')
    );
end entity;

architecture rtl of unified_memory is
    type memory_array is array (0 to 4095) of std_logic_vector(31 downto 0);

    -- synthesis translate_off
    impure function load_memory(filename : string) return memory_array is
        file image_file : text open read_mode is filename;
        variable line_buffer : line;
        variable bits : bit_vector(31 downto 0);
        variable valid : boolean;
        variable image : memory_array := (others => (others => '0'));
    begin
        for index in image'range loop
            exit when endfile(image_file);
            readline(image_file, line_buffer);
            read(line_buffer, bits, valid);
            assert valid report "Invalid RAM image word at address " & integer'image(index)
                severity failure;
            image(index) := to_stdlogicvector(bits);
        end loop;
        assert endfile(image_file) report "RAM image has more than 4096 words" severity failure;
        return image;
    end function;
    -- synthesis translate_on

    signal memory : memory_array
        -- synthesis translate_off
        := load_memory(MEMORY_FILE)
        -- synthesis translate_on
        ;
    attribute ramstyle : string;
    attribute ramstyle of memory : signal is "M10K, no_rw_check";
    attribute ram_init_file : string;
    attribute ram_init_file of memory : signal is "program.mif";
begin
    -- One physical array. Port A fetches instructions, port B handles all
    -- data, stack and vector traffic. The arbiter prevents mixed-port collisions.
    process (clk)
    begin
        if rising_edge(clk) then
            if fetch_enable = '1' then
                fetch_data <= memory(to_integer(fetch_address));
            end if;
            if write_enable = '1' then
                memory(to_integer(address)) <= write_data;
            elsif read_enable = '1' then
                read_data <= memory(to_integer(address));
            end if;
        end if;
    end process;
end architecture;
