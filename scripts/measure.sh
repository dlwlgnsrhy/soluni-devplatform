#!/usr/bin/env bash
# 이 파일은 소유자의 지시에 따라 AI 에이전트가 작성했습니다.
# 로컬 개발 플랫폼 도입 전/후 상태를 비교하기 위한 읽기 전용 측정 스크립트입니다.
# macOS 기본 명령(ps, lsof, vm_stat, top)만 사용하며 sudo를 쓰지 않습니다.
# 실행 결과는 타임스탬프가 포함된 JSON 한 줄(NDJSON)로 표준 출력에 찍습니다.

set -euo pipefail

TS="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"

# 1. 현재 리스닝 중인 TCP 포트 목록을 수집합니다.
LSOF_OUT="$(lsof -nP -iTCP -sTCP:LISTEN 2>/dev/null || true)"

# 2. 전체 프로세스의 PID, PGID, CPU%, 실행 시간, RSS(KB), 명령줄을 수집합니다.
PS_OUT="$(ps -axo pid=,pgid=,pcpu=,etime=,rss=,command= 2>/dev/null || true)"

# 3. macOS 호스트 메모리 통계를 수집합니다.
VM_STAT_OUT="$(vm_stat 2>/dev/null || true)"

# 4. macOS 전체 CPU 사용률 요약을 1회 수집합니다.
TOP_OUT="$(top -l 1 -n 0 2>/dev/null || top -l 1 2>/dev/null || true)"

# 5. 수집한 텍스트를 단일 awk 프로세스로 파싱해 JSON 한 줄로 출력합니다.
# 임시 파일을 만들지 않으며 macOS 기본 awk(BSD awk) 문법만 사용합니다.
{
  printf '===SECTION:LSOF===\n%s\n' "$LSOF_OUT"
  printf '===SECTION:PS===\n%s\n' "$PS_OUT"
  printf '===SECTION:VMSTAT===\n%s\n' "$VM_STAT_OUT"
  printf '===SECTION:TOP===\n%s\n' "$TOP_OUT"
} | awk -v ts="$TS" '
function json_escape(s) {
  gsub(/\\/, "\\\\", s)
  gsub(/"/, "\\\"", s)
  gsub(/\t/, "\\t", s)
  gsub(/\r/, "", s)
  gsub(/\n/, " ", s)
  return s
}

function port_to_track(p) {
  if (p >= 7000 && p <= 7399) return "bids"
  if (p >= 8100 && p <= 8199) return "platform"
  if (p >= 8200 && p <= 8299) return "secure"
  if (p >= 8300 && p <= 8399) return "b2c"
  if (p >= 8400 && p <= 8499) return "brand_web"
  if (p >= 8500 && p <= 8599) return "client-a"
  if (p >= 8600 && p <= 8699) return "client-b"
  if (p == 3077 || (p >= 8700 && p <= 8799)) return "client-c"
  if (p == 3300) return "tower"
  if (p == 5432) return "postgres"
  return ""
}

function etime_to_sec(et,    d_parts, n_d, days, rest, t_parts, n_t) {
  days = 0
  rest = et
  n_d = split(et, d_parts, "-")
  if (n_d == 2) {
    days = d_parts[1] + 0
    rest = d_parts[2]
  }
  n_t = split(rest, t_parts, ":")
  if (n_t == 3) {
    return days * 86400 + (t_parts[1] + 0) * 3600 + (t_parts[2] + 0) * 60 + (t_parts[3] + 0)
  } else if (n_t == 2) {
    return days * 86400 + (t_parts[1] + 0) * 60 + (t_parts[2] + 0)
  }
  return 0
}

function is_dev_server(cmd_l) {
  # 측정 스크립트 자체나 awk 프로세스는 제외합니다.
  if (index(cmd_l, "measure.sh") > 0) return 0
  if (cmd_l ~ /(^|[ \/])awk([ \t]|$)/) return 0
  # 상시 도구(MCP 프록시, 에디터·앱 내부 node, 관제 화면)는 테스트 서버가 아니므로 뺍니다.
  if (cmd_l ~ /mcp|\.app\/contents|\.tower-local|language.?server|tsserver|copilot/) return 0

  # node, vite, next, java/gradle bootRun, python uvicorn/flask, go run 대상만 판별합니다.
  if (cmd_l ~ /(^|[ \/])node([ \t]|$)/) return 1
  if (cmd_l ~ /(^|[ \/])vite([ \t]|$)/ || index(cmd_l, "/.bin/vite") > 0) return 1
  if (cmd_l ~ /(^|[ \/])next([ \t]|$)/ || index(cmd_l, "/.bin/next") > 0) return 1
  if (cmd_l ~ /(java|gradle).*bootrun/) return 1
  if (cmd_l ~ /python[0-9.]*.*(uvicorn|flask)/ || cmd_l ~ /(^|[ \/])(uvicorn|flask)([ \t]|$)/) return 1
  if (cmd_l ~ /(^|[ \/])go[ \t]+run([ \t]|$)/) return 1
  return 0
}

function is_docker_k3d_vm(cmd_l) {
  if (index(cmd_l, "measure.sh") > 0) return 0
  if (cmd_l ~ /(com\.docker\.virtualization|com\.docker\.|docker|orbstack|colima|limactl|qemu-system|k3d)/) {
    return 1
  }
  return 0
}

BEGIN {
  section = ""
  long_dev_count = 0
  total_ps_cpu = 0
  docker_vm_rss_kb = 0
  docker_vm_proc_count = 0
  page_size = 16384
  vm_active = 0
  vm_wired = 0
  vm_compressed = 0
  vm_free = 0
  top_user = 0
  top_sys = 0
  top_idle = 0

  # 수동 분배 포트 표의 트랙 목록을 초기화합니다.
  track_names[1] = "bids"
  track_names[2] = "platform"
  track_names[3] = "secure"
  track_names[4] = "b2c"
  track_names[5] = "brand_web"
  track_names[6] = "client-a"
  track_names[7] = "client-b"
  track_names[8] = "client-c"
  track_names[9] = "tower"
  track_names[10] = "postgres"
  track_total = 10
  for (i = 1; i <= track_total; i++) {
    track_listeners[track_names[i]] = 0
  }
}

/^===SECTION:/ {
  section = $0
  next
}

section == "===SECTION:LSOF===" {
  if ($0 == "" || $1 == "COMMAND") next
  pid = $2
  if (pid !~ /^[0-9]+$/) next
  addr = $(NF - 1)
  n_p = split(addr, p_parts, ":")
  port_str = p_parts[n_p]
  if (port_str !~ /^[0-9]+$/) next
  port = port_str + 0

  # 같은 PID가 IPv4/IPv6로 같은 포트를 열었을 때 중복 계산하지 않습니다.
  key = pid ":" port
  if (!(key in seen_pid_port)) {
    seen_pid_port[key] = 1
    if (pid in pid_ports) {
      pid_ports[pid] = pid_ports[pid] "," port
    } else {
      pid_ports[pid] = "" port
    }

    port_pid_count[port]++
    tr = port_to_track(port)
    if (tr != "") {
      in_range_ports[port] = tr
      track_listeners[tr]++
      in_range_listeners_total++
    }
  }
  next
}

section == "===SECTION:PS===" {
  if ($0 ~ /^[ \t]*$/) next
  pid = $1
  pgid = $2
  pcpu = $3 + 0
  etime = $4
  rss = $5 + 0
  if (pid !~ /^[0-9]+$/) next

  cmd = $0
  sub(/^[ \t]*[^ \t]+[ \t]+[^ \t]+[ \t]+[^ \t]+[ \t]+[^ \t]+[ \t]+[^ \t]+[ \t]+/, "", cmd)
  cmd_l = tolower(cmd)

  total_ps_cpu += pcpu

  # 프로세스 그룹(PGID)별 CPU 합계를 집계합니다.
  pgid_cpu[pgid] += pcpu
  pgid_cnt[pgid] += 1
  if (!(pgid in pgid_max_cpu) || pcpu >= pgid_max_cpu[pgid]) {
    pgid_max_cpu[pgid] = pcpu
    pgid_cmd[pgid] = substr(cmd, 1, 80)
  }

  # Docker / k3d 관련 VM 프로세스의 메모리(RSS)를 합산합니다.
  if (is_docker_k3d_vm(cmd_l)) {
    docker_vm_rss_kb += rss
    docker_vm_proc_count++
  }

  # 2시간(7200초) 이상 실행 중인 개발 서버 프로세스를 기록합니다.
  elapsed_sec = etime_to_sec(etime)
  if (elapsed_sec >= 7200 && is_dev_server(cmd_l)) {
    long_dev_count++
    ld_pid[long_dev_count] = pid
    ld_pgid[long_dev_count] = pgid
    ld_cpu[long_dev_count] = pcpu
    ld_sec[long_dev_count] = elapsed_sec
    ld_ports[long_dev_count] = (pid in pid_ports) ? pid_ports[pid] : ""
    ld_cmd[long_dev_count] = substr(cmd, 1, 120)
  }
  next
}

section == "===SECTION:VMSTAT===" {
  if (index($0, "page size of") > 0) {
    for (i = 1; i <= NF; i++) {
      if ($i ~ /^[0-9]+$/) {
        page_size = $i + 0
        break
      }
    }
    next
  }
  val = $NF
  gsub(/\./, "", val)
  if (val !~ /^[0-9]+$/) next
  if ($0 ~ /^Pages active:/) vm_active = val + 0
  else if ($0 ~ /^Pages wired down:/) vm_wired = val + 0
  else if ($0 ~ /^Pages occupied by compressor:/) vm_compressed = val + 0
  else if ($0 ~ /^Pages free:/) vm_free = val + 0
  next
}

section == "===SECTION:TOP===" {
  if ($0 ~ /^CPU usage:/) {
    for (i = 1; i <= NF; i++) {
      if ($i ~ /%$/) {
        num = $i
        gsub(/%/, "", num)
        if ($(i + 1) ~ /^user/) top_user = num + 0
        else if ($(i + 1) ~ /^sys/) top_sys = num + 0
        else if ($(i + 1) ~ /^idle/) top_idle = num + 0
      }
    }
  }
  next
}

END {
  # 수동 분배 포트 대역 내 중복 리스너(같은 포트에 서로 다른 PID가 2개 이상)를 셉니다.
  dup_port_count = 0
  dup_ports_json = ""
  for (port in in_range_ports) {
    if (port_pid_count[port] > 1) {
      dup_port_count++
      if (dup_ports_json != "") dup_ports_json = dup_ports_json ","
      dup_ports_json = dup_ports_json sprintf("{\"port\":%d,\"track\":\"%s\",\"pid_count\":%d}", port + 0, in_range_ports[port], port_pid_count[port])
    }
  }

  # 2시간 초과 장기 개발 서버 JSON 배열을 만듭니다.
  ld_json = ""
  for (i = 1; i <= long_dev_count; i++) {
    if (i > 1) ld_json = ld_json ","
    ports_arr = ""
    if (ld_ports[i] != "") {
      n_lp = split(ld_ports[i], lp_arr, ",")
      for (j = 1; j <= n_lp; j++) {
        if (j > 1) ports_arr = ports_arr ","
        ports_arr = ports_arr (lp_arr[j] + 0)
      }
    }
    ld_json = ld_json sprintf("{\"pid\":%d,\"pgid\":%d,\"cpu_pct\":%.1f,\"elapsed_sec\":%d,\"ports\":[%s],\"command\":\"%s\"}",
      ld_pid[i] + 0, ld_pgid[i] + 0, ld_cpu[i], ld_sec[i], ports_arr, json_escape(ld_cmd[i]))
  }

  # 프로세스 그룹별 CPU 상위 10개를 선택합니다(BSD awk 호환 정렬).
  top_k = 10
  pg_json = ""
  selected = 0
  for (k = 1; k <= top_k; k++) {
    best_pgid = ""
    best_cpu = -1
    for (g in pgid_cpu) {
      if (!(g in used_pgid) && pgid_cpu[g] > best_cpu && pgid_cpu[g] > 0) {
        best_cpu = pgid_cpu[g]
        best_pgid = g
      }
    }
    if (best_pgid == "") break
    used_pgid[best_pgid] = 1
    selected++
    if (selected > 1) pg_json = pg_json ","
    pg_json = pg_json sprintf("{\"pgid\":%d,\"cpu_pct\":%.1f,\"process_count\":%d,\"sample_cmd\":\"%s\"}",
      best_pgid + 0, pgid_cpu[best_pgid], pgid_cnt[best_pgid], json_escape(pgid_cmd[best_pgid]))
  }

  # 트랙별 수동 포트 대역 리스너 수를 JSON 객체로 만듭니다.
  tr_json = ""
  for (i = 1; i <= track_total; i++) {
    tname = track_names[i]
    if (i > 1) tr_json = tr_json ","
    tr_json = tr_json sprintf("\"%s\":%d", tname, track_listeners[tname])
  }

  # 메모리 값을 MB 단위로 계산합니다.
  docker_vm_mb = docker_vm_rss_kb / 1024.0
  active_mb = (vm_active * page_size) / 1048576.0
  wired_mb = (vm_wired * page_size) / 1048576.0
  compressed_mb = (vm_compressed * page_size) / 1048576.0
  free_mb = (vm_free * page_size) / 1048576.0

  printf "{\"timestamp\":\"%s\",\"long_running_dev_servers_gt_2h\":{\"count\":%d,\"processes\":[%s]},\"hand_split_port_ranges\":{\"duplicate_port_listeners_count\":%d,\"duplicate_ports\":[%s],\"in_range_listeners_total\":%d,\"listeners_by_track\":{%s}},\"cpu_by_process_group\":{\"total_ps_cpu_pct\":%.1f,\"top_groups\":[%s]},\"host_cpu_top\":{\"user_pct\":%.1f,\"sys_pct\":%.1f,\"idle_pct\":%.1f},\"docker_k3d_vm_memory\":{\"rss_mb\":%.1f,\"process_count\":%d},\"host_memory_vm_stat\":{\"active_mb\":%.1f,\"wired_mb\":%.1f,\"compressed_mb\":%.1f,\"free_mb\":%.1f}}\n",
    ts,
    long_dev_count, ld_json,
    dup_port_count, dup_ports_json, in_range_listeners_total + 0, tr_json,
    total_ps_cpu, pg_json,
    top_user, top_sys, top_idle,
    docker_vm_mb, docker_vm_proc_count,
    active_mb, wired_mb, compressed_mb, free_mb
}
'
