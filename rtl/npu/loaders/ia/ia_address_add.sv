`default_nettype none

// 地址按定宽模加更新。
module ia_address_add #(
    parameter int unsigned p_width = 32
) (
    input wire logic [p_width-1:0] i_base /* 本次地址更新的基地址 */,
    input wire logic [p_width-1:0] i_step /* 本次地址更新的字节步长 */,
    output logic [p_width-1:0] o_address /* 基地址加步长后的定宽模地址 */
);
    assign o_address = i_base + i_step;
endmodule

`default_nettype wire
