from pathlib import Path
import hashlib

root = Path(__file__).resolve().parents[3]
source = root / "rtl/npu/loaders/kernel/kernel_loader_buffer.sv"
text = source.read_text()
old = """        assign read_row_ext[column] = (read_column <= p_index_width'(column)) ?
            ((p_index_width+1)'(column) - {1'b0, read_column}) :
            ((p_index_width+1)'(column + SIZE) - {1'b0, read_column});
        assign read_row[column] = read_row_ext[column][p_index_width-1:0];"""
new = """        if ((SIZE > 1) && ((SIZE & (SIZE-1)) == 0)) begin : g_simple_row
            assign read_row_ext[column] = '0;
            assign read_row[column] = p_index_width'(column) - read_column;
        end else begin : g_general_row
            assign read_row_ext[column] = (read_column <= p_index_width'(column)) ?
                ((p_index_width+1)'(column) - {1'b0, read_column}) :
                ((p_index_width+1)'(column + SIZE) - {1'b0, read_column});
            assign read_row[column] = read_row_ext[column][p_index_width-1:0];
        end"""
assert text.count(old) == 1
assert text.count("module kernel_loader_buffer #(") == 1
text = text.replace("module kernel_loader_buffer #(", "module kernel_loader_buffer_candidate #(", 1)
text = text.replace(old, new, 1)
out = root / "build/verification/kernel_address_probe/kernel_loader_buffer_candidate.sv"
out.write_text(text)
print("source sha256", hashlib.sha256(source.read_bytes()).hexdigest())
print("candidate sha256", hashlib.sha256(out.read_bytes()).hexdigest())
