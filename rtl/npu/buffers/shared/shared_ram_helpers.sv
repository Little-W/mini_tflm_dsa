// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// Consolidated single-caller domain helper modules (5 modules).

// --- shared_ram_capacity_next.sv ---
// 提前准备共享存储错误状态，四个读取请求按两个通道分组汇总。
module shared_ram_capacity_next (
    input wire logic i_access_enable, // 顶层允许当前任务访问共享存储。
    input wire logic i_cfg_valid, // 当前周期接收存储分配配置。
    input wire logic i_configuration_valid, // 新的输入与部分和空间分配合法。
    input wire logic i_current_fault, // 已经保存的容量或访问错误状态。
    input wire logic i_other_fault, // 输入访问或部分和写入存在错误。
    input wire logic [3:0] i_read_request, // 四个部分和通道的读取请求。
    input wire logic [3:0] i_read_fault_ready, // 对应读取请求将触发许可、地址或冲突错误。
    output logic o_next_fault // 下一时钟沿保存的容量或访问错误状态。
);
    logic [1:0] read_group_fault;
    logic prepared_fault;

    // 配置、原有错误和其他访问错误先独立归并。
    assign prepared_fault = (!i_cfg_valid && i_current_fault) ||
        (i_cfg_valid && !i_configuration_valid) ||
        (i_access_enable && i_other_fault);
    for (genvar group = 0; group < 2; group++) begin : g_read_group
        assign read_group_fault[group] =
            (i_read_request[2*group] && i_read_fault_ready[2*group]) ||
            (i_read_request[2*group+1] && i_read_fault_ready[2*group+1]);
    end
    assign o_next_fault = prepared_fault || (i_access_enable && (|read_group_fault));
endmodule

// --- ia_channel_segment_enable.sv ---
// 两个端口分别检查目标分段，第一端口优先选择并同时合并访问及碰撞资格。
module ia_channel_segment_enable (
    input wire logic i_first_request, // 第一端口请求访问当前物理存储块
    input wire logic i_second_request, // 第二端口请求访问当前物理存储块
    input wire logic i_first_segment, // 第一端口地址属于当前存储分段
    input wire logic i_second_segment, // 第二端口地址属于当前存储分段
    input wire logic i_permitted, // 当前访问不存在阻止操作的端口碰撞
    input wire logic i_access_enabled, // 当前配置及故障状态允许存储访问
    output wire logic o_enable // 按端口优先顺序选择的分段访问资格
);
    assign o_enable = i_access_enabled && i_permitted &&
        ((i_first_request && i_first_segment) ||
         (i_second_request && !i_first_request && i_second_segment));
endmodule

// --- ps_channel_write_enable.sv ---
// 部分和写入资格同时检查目标地址、读取碰撞和当前访问状态。
// 各项地址关系独立计算，请求信号在本模块内直接形成最终写入条件。
module ps_channel_write_enable (
    input wire logic i_write_request, // 当前通道的部分和写入请求
    input wire logic i_read_request, // 当前通道的部分和读取请求
    input wire logic i_read_valid, // 当前读取地址位于已分配空间内
    input wire logic i_address_equal, // 读写地址指向同一个部分和字
    input wire logic i_destination_valid, // 写入地址位于当前目标银行的有效范围
    input wire logic i_access_enabled, // 当前配置允许接受存储访问
    output logic o_selection_eligible, // 已通过目标银行与读写冲突检查的写入请求
    output logic o_access_eligible // 同时满足当前配置访问条件的写入请求
);
    assign o_selection_eligible = i_write_request && i_destination_valid &&
        !(i_read_request && i_read_valid && i_address_equal);
    assign o_access_eligible = i_access_enabled && i_write_request && i_destination_valid &&
        !(i_read_request && i_read_valid && i_address_equal);
endmodule

// --- ps_channel_read_enable.sv ---
// 部分和读取使能合并当前请求、空间范围、目标银行和访问许可。
// 地址关系独立准备，晚到的读取请求在此直接参与最终端口使能。
module ps_channel_read_enable (
    input wire logic i_read_request, // 当前部分和通道的读取请求
    input wire logic i_address_valid, // 读取地址位于已分配空间内
    input wire logic i_bank_match, // 读取地址属于当前目标银行
    input wire logic i_access_enabled, // 当前配置和故障状态允许访问
    input wire logic i_path_enable, // 当前计算通路允许访问共享存储
    output logic o_enable // 同时满足全部条件的读取使能
);
    assign o_enable = i_read_request && i_address_valid && i_bank_match &&
        i_access_enabled && i_path_enable;
endmodule

// --- ps_channel_request_fault.sv ---
// 检查一个存储通道的请求许可、地址范围和同地址读写冲突。
// 未访问的通道不产生错误，请求到来时直接汇总所有独立准备的检查结果。
module ps_channel_request_fault (
    input wire logic i_read_request, // 当前通道的读取请求
    input wire logic i_write_request, // 当前通道的写入请求
    input wire logic i_read_valid, // 读取地址位于已分配空间内
    input wire logic i_write_valid, // 写入地址位于已分配空间内
    input wire logic i_address_equal, // 读写请求指向同一存储字
    input wire logic i_access_enabled, // 当前配置允许接受存储访问
    output logic o_request_fault // 当前通道存在许可、越界或同地址冲突错误
);
    assign o_request_fault = (i_read_request && (!i_access_enabled || !i_read_valid)) ||
        (i_write_request && (!i_access_enabled || !i_write_valid)) ||
        (i_read_request && i_write_request && i_address_equal);
endmodule

`default_nettype wire
