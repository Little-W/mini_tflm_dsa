# RTL 手册维护与检查工具

本目录提供面向 `docs/rtl_manual/` 的自动化校验与插图导出脚本，可在提交代码或修改 RTL 模块后快速同步和验证文档质量。

## 工具清单

| 脚本 | 用途 |
| --- | --- |
| `scripts/docs/check_rtl_manual.py` | 校验文档内相对链接与锚点完整性、统计 `rtl/` 模块覆盖率、检测 `.drawio`/`.png` 资产是否同步，并执行中文技术文档排版与用词检查。 |
| `scripts/docs/render_drawio.py` | 批量将 `.drawio` 图源导出为 `.svg` 与 `.png`；若本机未安装 `drawio` CLI，自动回退至 Python SVG + WeasyPrint + `pdftoppm` 离线渲染链路。 |

## 常用命令

```bash
# 1. 运行全量一致性与排版检查
python3 scripts/docs/check_rtl_manual.py

# 2. 严格模式（适合接入 CI，存在锚点失效、缺失 PNG 或排版告警即返回非零）
python3 scripts/docs/check_rtl_manual.py --strict

# 3. 导出 JSON 报告以便归档或比对
python3 scripts/docs/check_rtl_manual.py --json build/rtl_manual_report.json

# 4. 批量导出单个或多个 .drawio 图源
python3 scripts/docs/render_drawio.py docs/rtl_manual/figures/conv/descriptor-read-state.drawio
python3 scripts/docs/render_drawio.py docs/rtl_manual/figures/conv/hierarchy/ --dpi 180

# 5. 重新生成描述符与几何模块层次图（默认不含易变的源码行号）
python3 docs/rtl_manual/figures/conv/generate_hierarchy.py
```
