# Archived Legacy RTL & Monitors

This directory preserves unreferenced legacy RTL and verification monitor files retired via `git mv` (never deleted via `rm` or `git rm`) during branch `cleanup/hierarchy-and-orphans`.

## Archived Files

1. **`rtl/npu/conv/im2col/descriptor/admission/conv_descriptor_output_accept.sv`**
   - Reason: Uninstantiated by `npu_top`, `npu_axil_top`, `axil_top_with_ram`, and unreferenced by any active testbench or script under `verif/`, `veri/`, or `asic/`.
2. **`rtl/npu/conv/im2col/request/context/conv_request_pixel_select.sv`**
   - Reason: Uninstantiated by `npu_top`, `npu_axil_top`, `axil_top_with_ram`, and unreferenced by any active testbench or script under `verif/`, `veri/`, or `asic/`.
3. **`verif/monitors/support/npu_output_pipeline_observer.sv`**
   - Reason: Obsolete/broken after the unified output pipeline refactor (`u_vec_s8_to_fifo` and `fifo_s8_output_*` were removed from `npu_output_pipeline.sv` in favor of `u_ps_result_ring_bridge` -> `u_vec_requant` -> `u_requant_to_oa_packer` -> `u_oa_writer`). Removed from `veri/flist/npu_observers.f`.

## Note on Testbench-Only Legacy RTL

78 additional uninstantiated RTL files under `rtl/{npu,common}/` (53 removed from `asic/synthesis/filelists/npu_top.f` and 25 already absent from both `npu_top.f` and `dut_axil.f`) remain in their original paths because they are still referenced directly or transitively by unit/formal testbenches under `verif/`.
