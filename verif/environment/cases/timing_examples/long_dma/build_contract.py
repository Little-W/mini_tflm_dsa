#!/usr/bin/env python3
"""Validate complete DMA traces and describe real event-centered views."""
import csv
import hashlib
import json
import re
from collections import deque
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
OUT = ROOT / "build/timing_examples/long_dma"
TB = "test/timing_examples/long_dma/long_dma_tb.sv"


def signal(column, name, width, group, radix=10, valid=None, labels=None):
    result = {"column": column, "name": name, "width": width, "radix": radix, "group": group}
    if valid:
        result["valid"] = valid
    if labels:
        result["labels"] = labels
    return result


SIGNALS = [
    signal("rst_n", "rst_n", 1, "配置"),
    signal("conv_cfg_valid", "conv_cfg_valid", 1, "配置"),
    signal("conv_cfg_ready", "conv_cfg_ready", 1, "配置"),
    signal("win_req_valid", "win_req_valid", 1, "窗口请求"),
    signal("win_req_ready", "win_req_ready", 1, "窗口请求"),
    signal("win_req_tag", "win_req_tag", 2, "窗口请求", valid="win_req_valid"),
    signal("win_req_p0", "win_req_p0", 32, "窗口请求", 16, "win_req_valid"),
    signal("win_req_q0", "win_req_q0", 32, "窗口请求", 16, "win_req_valid"),
    signal("win_req_cols", "win_req_cols", 32, "窗口请求", valid="win_req_valid"),
    signal("win_busy", "win_busy", 1, "窗口请求"),
    signal("queue_count", "u_window_queue.count", 3, "队列"),
    signal("queue_active_count", "u_window_queue.active_count", 2, "队列"),
    signal("queue_failed", "u_window_queue.failed", 1, "队列"),
    signal("win_frontend_valid", "win_frontend_valid", 1, "前端"),
    signal("fe_tile_ready", "fe_tile_ready", 1, "前端"),
    signal("fe_wr_valid", "fe_wr_valid", 1, "前端"),
    signal("fe_input_ready", "fe_input_ready", 1, "前端"),
    signal("fe_output_valid", "fe_output_valid", 1, "前端"),
    signal("fe_done", "fe_done", 1, "前端"),
    signal("fe_tile_error", "fe_tile_error", 1, "前端"),
    signal("cache_port_valid", "cache_port_valid", 1, "缓存"),
    signal("cache_port_ready", "cache_port_ready", 1, "缓存"),
    signal("cache_request_addr", "request_addr_q", 32, "缓存", 16, "cache_port_valid"),
    signal("cache_req_fire", "req_fire", 1, "缓存"),
    signal("cache_lookup_range", "lookup_range", 1, "缓存", valid="cache_req_fire"),
    signal("cache_lookup_hit", "lookup_hit", 1, "缓存", valid="cache_req_fire"),
    signal("cache_fill_state", "fill_state", 2, "缓存", labels={"0": "F_IDLE", "1": "F_REQ", "2": "F_DATA"}),
    signal("cache_rsp_valid", "cache_rsp_valid", 1, "缓存"),
    signal("cache_rsp_ready", "cache_rsp_ready", 1, "缓存"),
    signal("m_axi_arvalid", "m_axi_arvalid", 1, "AXI地址"),
    signal("m_axi_arready", "m_axi_arready", 1, "AXI地址"),
    signal("m_axi_araddr", "m_axi_araddr", 32, "AXI地址", 16, "m_axi_arvalid"),
    signal("m_axi_arlen", "m_axi_arlen", 8, "AXI地址", valid="m_axi_arvalid"),
    signal("m_axi_arsize", "m_axi_arsize", 3, "AXI地址", valid="m_axi_arvalid"),
    signal("m_axi_arburst", "m_axi_arburst", 2, "AXI地址", valid="m_axi_arvalid"),
    signal("m_axi_rvalid", "m_axi_rvalid", 1, "AXI响应"),
    signal("m_axi_rready", "m_axi_rready", 1, "AXI响应"),
    signal("m_axi_rdata", "m_axi_rdata", 32, "AXI响应", 16, "m_axi_rvalid"),
    signal("m_axi_rresp", "m_axi_rresp", 2, "AXI响应", valid="m_axi_rvalid"),
    signal("m_axi_rlast", "m_axi_rlast", 1, "AXI响应", valid="m_axi_rvalid"),
    signal("win_rsp_valid", "win_rsp_valid", 1, "窗口响应"),
    signal("win_rsp_ready", "win_rsp_ready", 1, "窗口响应"),
    signal("win_rsp_tag", "win_rsp_tag", 2, "窗口响应", valid="win_rsp_valid"),
    signal("win_rsp_col", "win_rsp_col", 32, "窗口响应", 16, "win_rsp_valid"),
    signal("win_rsp_mask", "win_rsp_mask", 16, "窗口响应", 16, "win_rsp_valid"),
    signal("win_rsp_data0", "win_rsp_data[0]", 16, "窗口响应", 16, "win_rsp_valid"),
    signal("win_rsp_data15", "win_rsp_data[15]", 16, "窗口响应", 16, "win_rsp_valid"),
    signal("win_rsp_last", "win_rsp_last", 1, "窗口响应", valid="win_rsp_valid"),
    signal("win_rsp_error", "win_rsp_error", 1, "窗口响应", valid="win_rsp_valid"),
    signal("conv_error", "conv_error", 1, "状态"),
    signal("conv_busy", "conv_busy", 1, "状态"),
    signal("rd_busy", "rd_busy", 1, "状态"),
    signal("rd_done", "rd_done", 1, "状态"),
]
INPUTS = ("rst_n", "conv_cfg_valid", "win_req_valid", "win_req_tag", "win_req_p0", "win_req_q0",
          "win_req_cols", "win_rsp_ready", "m_axi_arready", "m_axi_rvalid", "m_axi_rdata", "m_axi_rresp", "m_axi_rlast")


def check(condition, message):
    if not condition:
        raise ValueError(message)


def first(rows, condition, name):
    for r in rows:
        if condition(r):
            return int(r["cycle"])
    raise ValueError("missing event: " + name)


def on(row, *fields):
    return all(row[field] == "1" for field in fields)


def open_trace(path):
    with path.open(newline="") as stream:
        rows = list(csv.DictReader(stream))
    check(rows and len(rows)%2 == 0, f"incomplete trace: {path}")
    for cycle in range(len(rows)//2):
        pre, post = rows[2*cycle:2*cycle+2]
        check(None not in pre and None not in post and
              all(value is not None for value in (*pre.values(), *post.values())), f"malformed CSV row {cycle}")
        check(pre["cycle"] == post["cycle"] == str(cycle) and
              pre["phase"] == "pre" and post["phase"] == "post" and
              pre["clk"] == "0" and post["clk"] == "1", f"bad cycle phases: {cycle}")
        check(all(pre[x] == post[x] for x in INPUTS), f"external input changed across edge: {cycle}")
        for row in (pre, post):
            full = int(row["win_rsp_data"], 16)
            check((full & 0xffff) == int(row["win_rsp_data0"], 16) and
                  ((full >> 240) & 0xffff) == int(row["win_rsp_data15"], 16), f"packed data mismatch: {cycle}")
        for s in SIGNALS:
            for row in (pre, post):
                value = int(row[s["column"]], s["radix"])
                check(0 <= value < 2**s["width"], f"signal out of range: {s['column']} cycle {cycle}")
    check(rows[0]["rst_n"] == "0", "trace does not start during reset")
    for cycle in range(len(rows)//2-1):
        a, b = rows[2*cycle], rows[2*cycle+2]
        for valid, ready, payload in (
            ("m_axi_arvalid", "m_axi_arready", ("m_axi_araddr", "m_axi_arlen", "m_axi_arsize", "m_axi_arburst")),
            ("m_axi_rvalid", "m_axi_rready", ("m_axi_rdata", "m_axi_rresp", "m_axi_rlast")),
            ("win_rsp_valid", "win_rsp_ready", ("win_rsp_tag", "win_rsp_col", "win_rsp_mask", "win_rsp_data", "win_rsp_last", "win_rsp_error")),
        ):
            if a[valid] == "1" and a[ready] == "0":
                check(b[valid] == "1" and all(a[key] == b[key] for key in payload),
                      f"stalled {valid} changed after cycle {cycle}")
    return rows[::2], rows[1::2]


def view(identifier, title, center, last, columns):
    start = min(max(center-4, 0), max(last-9, 0))
    return {"id": identifier, "title": title, "start": start, "end": min(start+9, last), "columns": columns}


def examine(case_id, title, path, log_path, scenario):
    pre, post = open_trace(path)
    log = log_path.read_text()
    match = re.search(r"LONG_DMA_PASS scenario=(\d+) accepted=(\d+) retired=(\d+) normal=(\d+) errors=(\d+) ar=(\d+) beats=(\d+) bad_beats=(\d+) cache_hits=(\d+) cache_misses=(\d+) rsp_stalls=(\d+) ar_stalls=(\d+) cycles=(\d+)", log)
    check(match is not None and int(match.group(1)) == scenario, f"testbench pass marker absent: {log_path}")
    names = ("scenario", "accepted", "retired", "normal", "errors", "ar", "beats", "bad_beats",
             "cache_hits", "cache_misses", "rsp_stalls", "ar_stalls", "cycles")
    stats = dict(zip(names, map(int, match.groups())))
    check(stats["cycles"] == len(pre), f"trace does not cover every clock edge: {case_id}")
    events = []
    bus_beat = 0
    axi_addr, axi_beats_left = 0, 0
    pending = deque()
    sample_comparisons = 0
    event_count = {key: 0 for key in ("accepted", "retired", "ar", "beats", "bad_beats", "cache_hits", "cache_misses", "rsp_stalls", "ar_stalls")}
    previous = None
    for row, after in zip(pre, post):
        cycle = int(row["cycle"])
        def event(name):
            events.append({"cycle": cycle, "name": name})
        if previous is None or row["rst_n"] != previous["rst_n"]:
            event("复位释放" if row["rst_n"] == "1" else "复位有效")
        if on(row, "conv_cfg_valid", "conv_cfg_ready"):
            event("接收卷积配置")
        if on(row, "win_req_valid", "win_req_ready"):
            event_count["accepted"] += 1
            pending.append((int(row["win_req_p0"],16), int(row["win_req_q0"],16), int(row["win_req_tag"])))
            event(f"接收窗口 tag={row['win_req_tag']} q=0x{row['win_req_q0']}")
        if on(row, "cache_req_fire", "cache_lookup_range"):
            hit = row["cache_lookup_hit"] == "1"
            event_count["cache_hits" if hit else "cache_misses"] += 1
            event("缓存查询命中" if hit else "缓存查询未命中")
        if on(row, "win_frontend_valid", "fe_tile_ready"):
            event("窗口描述符发送至前端")
        if on(row, "cache_port_valid", "cache_port_ready"):
            event(f"前端请求缓存地址0x{row['cache_request_addr']}")
        if row["m_axi_arvalid"] == "1" and row["m_axi_arready"] == "0":
            event_count["ar_stalls"] += 1
            if previous is None or previous["m_axi_arvalid"] != "1" or previous["m_axi_arready"] != "0":
                event("AXI读地址等待接收")
        if on(row, "m_axi_arvalid", "m_axi_arready"):
            event_count["ar"] += 1; bus_beat = 0
            check(axi_beats_left == 0, "overlapping AXI burst in trace")
            check(row["m_axi_arsize"] == "2" and row["m_axi_arburst"] == "1" and int(row["m_axi_araddr"],16)%4 == 0,
                  "AXI transfer size or alignment mismatch")
            axi_addr = int(row["m_axi_araddr"],16)
            axi_beats_left = int(row["m_axi_arlen"])+1
            event(f"接收AXI读地址0x{row['m_axi_araddr']}，{int(row['m_axi_arlen'])+1}拍")
        if on(row, "m_axi_rvalid", "m_axi_rready"):
            event_count["beats"] += 1; bus_beat += 1
            check(axi_beats_left > 0, "AXI response without address")
            expected_word = sum((((((axi_addr+b)*29) ^ ((axi_addr+b)>>4) ^ ((axi_addr+b)>>8) ^ 0x5a) & 255) << (8*b)) for b in range(4))
            check(int(row["m_axi_rdata"],16) == expected_word, f"AXI data mismatch at cycle {cycle}")
            check((row["m_axi_rlast"] == "1") == (axi_beats_left == 1), f"AXI last mismatch at cycle {cycle}")
            axi_addr += 4; axi_beats_left -= 1
            error = int(row["m_axi_rresp"]) != 0
            event_count["bad_beats"] += int(error)
            event(f"接收AXI第{bus_beat}拍" + ("，读响应错误" if error else "") + ("，末拍" if row["m_axi_rlast"] == "1" else ""))
        if row["win_rsp_valid"] == "1" and row["win_rsp_ready"] == "0":
            event_count["rsp_stalls"] += 1
            if previous is None or previous["win_rsp_valid"] != "1" or previous["win_rsp_ready"] != "0":
                event("窗口响应等待接收")
        if on(row, "fe_wr_valid", "fe_input_ready"):
            event("前端输出进入DMA寄存器")
        if on(row, "win_rsp_valid", "win_rsp_ready"):
            event_count["retired"] += 1
            check(bool(pending), f"unexpected response at cycle {cycle}")
            position, q, tag = pending.popleft()
            check(int(row["win_rsp_tag"]) == tag and row["win_rsp_last"] == "1", f"tag or last mismatch at cycle {cycle}")
            if row["win_rsp_error"] == "1":
                check(int(row["win_rsp_mask"],16) == 0, f"error mask mismatch at cycle {cycle}")
            else:
                check(int(row["win_rsp_mask"],16) == 0xffff and int(row["win_rsp_col"],16) == 0,
                      f"normal response mask/column mismatch at cycle {cycle}")
                tap, channel = divmod(q,64)
                y, x = position//3 + tap//3, position%3 + tap%3
                word = int(row["win_rsp_data"],16)
                for lane in range(16):
                    address = 0x1000 + (y*5+x)*64 + channel + lane
                    byte = ((address*29) ^ (address>>4) ^ (address>>8) ^ 0x5a) & 255
                    expected = byte if byte < 128 else byte+0xff00
                    check(((word >> (lane*16)) & 0xffff) == expected,
                          f"window data mismatch at cycle {cycle} lane {lane}")
                    sample_comparisons += 1
            event(f"接收窗口响应 tag={row['win_rsp_tag']}" + ("，错误" if row["win_rsp_error"] == "1" else "，16通道数据"))
        if row["queue_count"] != after["queue_count"]:
            event(f"窗口队列项数变为{after['queue_count']}")
        if row["conv_error"] != after["conv_error"]:
            event("卷积读取错误置位" if after["conv_error"] == "1" else "卷积读取错误清除")
        if row["queue_failed"] != after["queue_failed"]:
            event("窗口队列进入错误状态" if after["queue_failed"] == "1" else "窗口队列错误状态清除")
        if row["cache_fill_state"] != after["cache_fill_state"]:
            event(f"缓存填充状态变为{after['cache_fill_state']}")
        if row["win_busy"] != after["win_busy"]:
            event("窗口队列忙" if after["win_busy"] == "1" else "窗口队列排空")
        if row["fe_done"] == "1":
            event("前端分块完成")
        previous = row
    for key, value in event_count.items():
        check(value == stats[key], f"event count mismatch {case_id} {key}: {value} vs {stats[key]}")
    check(not pending and axi_beats_left == 0 and sample_comparisons == stats["normal"]*16,
          f"unfinished transfers or sample count mismatch: {case_id}")
    check(stats["accepted"] == stats["retired"] and stats["rsp_stalls"] >= 3 and stats["ar_stalls"] >= 1,
          f"transaction completion or stall coverage failed: {case_id}")
    cfg = [int(x["cycle"]) for x in pre if on(x, "conv_cfg_valid", "conv_cfg_ready")]
    requests = [int(x["cycle"]) for x in pre if on(x, "win_req_valid", "win_req_ready")]
    request_rows = [x for x in pre if on(x, "win_req_valid", "win_req_ready")]
    response_rows = [x for x in pre if on(x, "win_rsp_valid", "win_rsp_ready")]
    query_rows = [x for x in pre if on(x, "cache_req_fire", "cache_lookup_range")]
    ars = [int(x["cycle"]) for x in pre if on(x, "m_axi_arvalid", "m_axi_arready")]
    check(all(x["m_axi_araddr"] == "00001300" and x["m_axi_arlen"] == "31"
              for x in pre if on(x, "m_axi_arvalid", "m_axi_arready")),
          f"unexpected cache-line address or burst length: {case_id}")
    rbeats = [int(x["cycle"]) for x in pre if on(x, "m_axi_rvalid", "m_axi_rready")]
    rsps = [int(x["cycle"]) for x in pre if on(x, "win_rsp_valid", "win_rsp_ready")]
    miss = first(pre, lambda r: on(r, "cache_req_fire", "cache_lookup_range") and r["cache_lookup_hit"] == "0", "cache miss")
    stall = first(pre, lambda r: r["win_rsp_valid"] == "1" and r["win_rsp_ready"] == "0", "response stall")
    last = int(pre[-1]["cycle"])
    views = [
        view("request-queue", "配置与窗口排队", requests[0]+1, last,
             ["rst_n", "conv_cfg_valid", "conv_cfg_ready", "win_req_valid", "win_req_ready", "win_req_tag", "win_req_q0", "queue_count", "win_frontend_valid", "fe_tile_ready"]),
        view("miss-address", "缓存未命中与AXI地址等待", miss+3, last,
             ["cache_port_valid", "cache_port_ready", "cache_request_addr", "cache_req_fire", "cache_lookup_range", "cache_lookup_hit", "cache_fill_state", "m_axi_arvalid", "m_axi_arready", "m_axi_araddr", "m_axi_arlen", "m_axi_arburst"]),
        view("fill-start", "缓存行返回的起始数据拍", rbeats[0], last,
             ["cache_fill_state", "m_axi_rvalid", "m_axi_rready", "m_axi_rdata", "m_axi_rresp", "m_axi_rlast", "queue_count", "win_busy"]),
        view("response-stall", "窗口输出及背压保持", stall, last,
             ["fe_wr_valid", "fe_input_ready", "fe_output_valid", "win_rsp_valid", "win_rsp_ready", "win_rsp_tag", "win_rsp_mask", "win_rsp_data0", "win_rsp_data15", "win_rsp_last", "win_rsp_error"]),
    ]
    if scenario == 1:
        check((stats["accepted"],stats["normal"],stats["errors"],stats["ar"],stats["beats"]) == (4,4,0,1,32), "cold/hit totals differ")
        check([r["cache_lookup_hit"] for r in query_rows] == ["0", "1", "1", "1"], "cold/hit query sequence differs")
        hit = first(pre, lambda r: on(r, "cache_req_fire", "cache_lookup_range", "cache_lookup_hit"), "cache hit")
        views += [view("fill-end", "缓存行末拍与输出准备", rbeats[-1], last,
                       ["cache_fill_state", "m_axi_rvalid", "m_axi_rready", "m_axi_rdata", "m_axi_rlast", "cache_rsp_valid", "cache_rsp_ready", "fe_wr_valid", "fe_input_ready"]),
                  view("subsequent-hit", "后续窗口的缓存命中", hit, last,
                       ["win_frontend_valid", "fe_tile_ready", "cache_port_valid", "cache_port_ready", "cache_request_addr", "cache_req_fire", "cache_lookup_range", "cache_lookup_hit", "win_rsp_valid", "win_rsp_ready", "win_rsp_tag"]),
                  view("completion", "末个窗口响应与队列排空", rsps[-1], last,
                       ["win_rsp_valid", "win_rsp_ready", "win_rsp_tag", "win_rsp_mask", "win_rsp_last", "win_rsp_error", "queue_count", "queue_active_count", "win_busy", "conv_busy", "conv_cfg_ready"])]
    else:
        check((stats["accepted"],stats["normal"],stats["errors"],stats["ar"],stats["beats"],stats["bad_beats"]) == (6,2,4,2,64,1), "error/recovery totals differ")
        check(len(cfg) == 2 and len(requests) == 6, "missing reconfiguration or requests")
        check([r["win_rsp_error"] for r in response_rows] == ["1", "1", "1", "1", "0", "0"],
              "error drain or recovery response order differs")
        check(all(r["rst_n"] == "1" for r in pre[cfg[0]:]), "reset occurred during error recovery")
        bad = first(pre, lambda r: on(r, "m_axi_rvalid", "m_axi_rready") and r["m_axi_rresp"] != "0", "error beat")
        failure = first(pre, lambda r: on(r, "win_rsp_valid") and r["win_rsp_error"] == "1", "window error")
        recovery = next(int(r["cycle"]) for r in pre if int(r["cycle"]) > cfg[1] and on(r, "win_rsp_valid", "win_rsp_ready") and r["win_rsp_error"] == "0")
        views += [view("error-beat", "AXI读响应错误与剩余返回", bad, last,
                       ["m_axi_rvalid", "m_axi_rready", "m_axi_rdata", "m_axi_rresp", "m_axi_rlast", "cache_fill_state", "queue_count", "conv_error"]),
                  view("error-drain", "窗口错误响应与队列排空", rsps[0]-1, last,
                       ["conv_error", "queue_failed", "queue_count", "queue_active_count", "win_rsp_valid", "win_rsp_ready", "win_rsp_tag", "win_rsp_error", "win_rsp_mask", "win_rsp_last"]),
                  view("reconfigure", "排空后重新配置", cfg[1], last,
                       ["rst_n", "conv_error", "rd_busy", "win_busy", "conv_cfg_valid", "conv_cfg_ready", "queue_count", "queue_failed", "win_req_valid", "win_req_ready"]),
                  view("recovery-response", "重新配置后的成功响应", recovery, last,
                       ["conv_error", "cache_req_fire", "cache_lookup_range", "cache_lookup_hit", "win_rsp_valid", "win_rsp_ready", "win_rsp_tag", "win_rsp_mask", "win_rsp_data0", "win_rsp_data15", "win_rsp_last", "win_rsp_error"]),
                  view("recovery-complete", "最后响应与恢复完成", rsps[-1], last,
                       ["conv_error", "cache_req_fire", "cache_lookup_range", "cache_lookup_hit", "win_rsp_valid", "win_rsp_ready", "win_rsp_tag", "win_rsp_mask", "win_rsp_last", "win_rsp_error", "queue_count", "win_busy", "conv_cfg_ready"])]
    expected_requests = [(4, 320, 0), (4, 336, 1), (4, 352, 2), (4, 368, 3)]
    if scenario == 2:
        expected_requests += [(4, 320, 0), (4, 336, 1)]
    check([(int(r["win_req_p0"],16), int(r["win_req_q0"],16), int(r["win_req_tag"]))
           for r in request_rows] == expected_requests, "window request sequence differs")
    for item in views:
        check(8 <= item["end"]-item["start"]+1 <= 12, f"view length invalid: {case_id} {item['id']}")
    indexed = {item["id"]: item for item in views}
    check(all(indexed["request-queue"]["start"] <= c <= indexed["request-queue"]["end"]
              for c in requests[:4]), f"request view omits a queued request: {case_id}")
    check(all(indexed["miss-address"]["start"] <= c <= indexed["miss-address"]["end"]
              for c in (miss, ars[0])), f"miss view omits cache query or AXI address: {case_id}")
    if scenario == 2:
        check(all(indexed["error-drain"]["start"] <= c <= indexed["error-drain"]["end"]
                  for c in rsps[:4]), "error view omits a terminal response")
        error_edge = next(e["cycle"] for e in events if e["name"] == "卷积读取错误置位")
        check(indexed["error-drain"]["start"] <= error_edge <= indexed["error-drain"]["end"],
              "error view omits error assertion")
    case = {"id": case_id, "title": title, "csv": str(path.relative_to(ROOT)), "clock_period_ns": 10,
            "parameters": {"SIZE": 16, "WINDOW_OUTSTANDING": 4, "WINDOW_LANES": 16, "BUS_WIDTH": 32,
                           "CONV_CACHE_SETS": 16, "CONV_CACHE_WAYS": 2, "CONV_LINE_BYTES": 128,
                           "REGISTER_DESCRIPTOR": 1, "REGISTER_ROW_ADDRESS": 1,
                           "REGISTER_CACHE_REQUEST": 1, "CACHE_RESPONSE_DEPTH": 2,
                           "input_base": "0x1000", "input_h": 5, "input_w": 5, "input_c": 64,
                           "group_c": 64, "group_offset": 0, "input_offset": 0,
                           "kernel_h": 3, "kernel_w": 3, "output_h": 3, "output_w": 3,
                           "stride": 1, "padding": 0, "input_s16": 0, "windowed": 1,
                           "bypass_cache": 0, "prefetch_enable": 0, "p0": 4, "columns": 16,
                           "window_q0": [320, 336, 352, 368] if scenario == 1 else [320, 336, 352, 368, 320, 336],
                           "error_axi_beat": None if scenario == 1 else 6,
                           "sample_byte": "((address*29) ^ (address>>4) ^ (address>>8) ^ 0x5a) & 0xff"},
            "signals": SIGNALS, "events": events, "views": views}
    detail = {"case": case_id, "trace_start_cycle": 0, "trace_end_cycle": last, "csv_rows": 2*len(pre),
              "statistics": stats, "cfg_cycles": cfg, "request_cycles": requests,
              "axi_address_cycles": ars, "axi_response_cycles": rbeats, "window_response_cycles": rsps,
              "normal_sample_comparisons": sample_comparisons,
              "axi_read_data_comparisons": stats["beats"],
              "axi_r_backpressure_cycles": sum(r["m_axi_rvalid"] == "1" and r["m_axi_rready"] == "0" for r in pre),
              "frontend_input_blocked_cycles": sum(r["fe_input_ready"] == "0" for r in pre),
              "maximum_queue_count": max(int(r["queue_count"]) for r in pre),
              "testbench_pass": True}
    return case, detail


def main():
    hashes = json.loads((OUT / "input-hashes.json").read_text())
    for name, expected in hashes.items():
        check(hashlib.sha256(Path(name).read_bytes()).hexdigest() == expected, "input changed: " + name)
    cases, details = [], []
    for case_id, title, file_stem, scenario in (
        ("dma-cold-hit", "冷缓存填充、响应背压与后续命中", "cold", 1),
        ("dma-error-recovery", "多窗口排队、读取错误排空及重新配置恢复", "error", 2),
    ):
        case, detail = examine(case_id, title, OUT / f"{file_stem}.csv", OUT / f"{file_stem}.log", scenario)
        cases.append(case); details.append(detail)
    contract = {"version": 1, "cases": cases}
    contract_path = OUT / "trace_contract.json"
    contract_text = json.dumps(contract, ensure_ascii=False, indent=2)+"\n"
    if not contract_path.exists() or contract_path.read_text() != contract_text:
        contract_path.write_text(contract_text)
    checks = {"status": "PASS", "source": TB, "inputs_sha256_file": "input-hashes.json",
              "verified_inputs": len(hashes), "clock_period_ns": 10,
              "support_sha256": {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest()
                                 for p in (ROOT / "test/timing_examples/long_dma/prepare.py",
                                           ROOT / "test/timing_examples/long_dma/run.sh",
                                           ROOT / "test/timing_examples/long_dma/build_contract.py")},
              "compile_job_id": (OUT / "compile-job-id.txt").read_text().strip(),
              "verilator": (OUT / "version.log").read_text().strip(),
              "compile_warning_types": sorted(set(re.findall(r"(?m)^%Warning-([A-Z0-9_]+):", (OUT / "compile-stderr.log").read_text()))),
              "compile_stderr": "compile-stderr.log",
              "commands": ["python3 test/timing_examples/long_dma/prepare.py",
                           "Verilator compile arguments: test/timing_examples/long_dma/run.sh",
                           "build/timing_examples/long_dma/obj/Vlong_dma_tb +scenario=1 +trace=cold.csv",
                           "build/timing_examples/long_dma/obj/Vlong_dma_tb +scenario=2 +trace=error.csv",
                           "python3 test/timing_examples/long_dma/build_contract.py"],
              "sampling": "pre: posedge前1ns；post: posedge后1ns；外部输入在negedge变化。",
              "assertions": ["每个成功窗口检查全部16个样本、掩码、列号、末拍和标签顺序",
                             "每个错误窗口检查错误标记、零掩码、末拍和标签顺序",
                             "AXI地址、AXI响应和窗口响应在有效但未接收时保持稳定",
                             "检查请求接收数、错误排空、重配置后成功和所有PRE/POST行"],
              "cases": details}
    (OUT / "checks.json").write_text(json.dumps(checks, ensure_ascii=False, indent=2)+"\n")
    print(json.dumps(checks, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
