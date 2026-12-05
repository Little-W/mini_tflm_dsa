# 卷积与向量处理 RTL 总览

`rtl/npu/conv` 包含虚拟矩阵分块路径、隐式 im2col 前端、AXI 读取保护和仲裁、向量处理引擎及其辅助模块。

im2col 表示按卷积窗口将输入组织成矩阵行列。隐式展开在计算需要时取得相应样本，无须在系统存储器中保存完整展开矩阵。向量处理中的 Softmax 对指数值进行归一化；具体定点格式和计算步骤见相应分册。

## 模块文档

- [按 RTL 层级浏览逐模块文档](conv/index.md)。每个模块文件包含独立接口表及现有功能、时序和图示说明。
- [卷积与向量处理详细说明](conv/reference.md)。
- [实例层次图目录](figures/conv/hierarchy/index.md)。

## 相关分册

- [流式路径及辅助模块](conv-stream.md)。
- [请求路径](conv-request.md)。
- [向量引擎及辅助模块](conv-vector.md)。
