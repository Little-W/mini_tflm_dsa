// SPDX-License-Identifier: Apache-2.0
`ifndef SYNTHESIS
/* verilator lint_off DECLFILENAME */
module conv_read_cache_observer;

wire [31:0] stat_hits;
wire [31:0] stat_misses;
wire [31:0] stat_read_bytes;
wire [31:0] stat_prefetch_lines;
wire [31:0] stat_prefetch_used;
wire [31:0] stat_prefetch_wasted;
wire [31:0] stat_prefetch_unused;
wire [31:0] stat_prefetch_bytes;
wire [31:0] stat_prefetch_late;
assign stat_hits=conv_read_cache.g_window.u_window.tb_observer.stat_hits;
assign stat_misses=conv_read_cache.g_window.u_window.tb_observer.stat_misses;
assign stat_read_bytes=conv_read_cache.g_window.u_window.tb_observer.stat_read_bytes;
assign stat_prefetch_lines=conv_read_cache.g_window.u_window.tb_observer.stat_prefetch_lines;
assign stat_prefetch_used=conv_read_cache.g_window.u_window.tb_observer.stat_prefetch_used;
assign stat_prefetch_wasted=conv_read_cache.g_window.u_window.tb_observer.stat_prefetch_wasted;
assign stat_prefetch_unused=conv_read_cache.g_window.u_window.tb_observer.stat_prefetch_unused;
assign stat_prefetch_bytes=conv_read_cache.g_window.u_window.tb_observer.stat_prefetch_bytes;
assign stat_prefetch_late=conv_read_cache.g_window.u_window.tb_observer.stat_prefetch_late;

endmodule
bind conv_read_cache conv_read_cache_observer tb_observer();
/* verilator lint_on DECLFILENAME */
`endif
