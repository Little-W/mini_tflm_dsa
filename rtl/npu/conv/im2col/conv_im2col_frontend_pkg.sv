// SPDX-License-Identifier: Apache-2.0
`default_nettype none

package conv_im2col_frontend_pkg; // 定义卷积展开前端在描述符解码、坐标计算、缓存读取及流式输出阶段共用的状态类型。
  typedef enum logic [26:0] {
    IDLE = 27'h000001,
    P_DECODE = 27'h000002,
    P_START = 27'h000004,
    P_WAIT = 27'h000008,
    Q_DECODE = 27'h000010,
    Q_START = 27'h000020,
    Q_WAIT = 27'h000040,
    K_DECODE = 27'h000080,
    K_START = 27'h000100,
    K_WAIT = 27'h000200,
    COORD = 27'h000400,
    COORD_SUM = 27'h000800,
    COORD_PAD = 27'h001000,
    ADDRESS = 27'h002000,
    ADDRESS_PIXEL = 27'h004000,
    ADDRESS_PRODUCT = 27'h008000,
    ADDRESS_BASE = 27'h010000,
    ADDRESS_CHANNEL = 27'h020000,
    FETCH = 27'h040000,
    WAIT_WORD = 27'h080000,
    STREAM = 27'h100000,
    ZERO_STREAM = 27'h200000,
    DESCRIPTOR_CHECK = 27'h400000,
    ADDRESS_MERGE = 27'h800000,
    ADDRESS_MATCH = 27'h1000000,
    COORD_BORROW = 27'h2000000,
    P_HISTORY = 27'h4000000
  } st_t;
endpackage

`default_nettype wire
