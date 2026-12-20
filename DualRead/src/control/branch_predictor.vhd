library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity branch_predictor is
    port (
        clk             : in  std_logic;
        reset           : in  std_logic;
        fetch_is_branch : in  std_logic;
        update_en       : in  std_logic;
        actual_taken    : in  std_logic;
        predicted_taken : out std_logic
    );
end entity branch_predictor;

architecture rtl of branch_predictor is
    signal counter : unsigned(1 downto 0) := "01";
begin
    predicted_taken <= '1' when fetch_is_branch = '1' and counter(1) = '1'
                       else '0';

    -- Synchronous reset matches processor_top and register_file (single reset domain).
    process(clk)
    begin
        if rising_edge(clk) then
            if reset = '1' then
                counter <= "01";
            elsif update_en = '1' then
                if actual_taken = '1' then
                    if counter /= "11" then
                        counter <= counter + 1;
                    end if;
                else
                    if counter /= "00" then
                        counter <= counter - 1;
                    end if;
                end if;
            end if;
        end if;
    end process;
end architecture rtl;
