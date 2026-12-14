#!/usr/bin/env bash
set -Eeuo pipefail
trap 'echo "[ERROR] Failed at line $LINENO" >&2; exit 2' ERR

# Default configuration
LOG_FILE="health_log.txt"
MAX_LOG_SIZE=1048576
MAX_BACKUPS=5

CPU_THRESHOLD=90
MEM_THRESHOLD=85
DISK_THRESHOLD=80

JSON_OUTPUT=false

usage() {
    cat <<EOF
System Health Monitor

Usage: $0 [OPTIONS]

Options:
  --cpu NUMBER     CPU usage warning threshold (default: 90%)
  --mem NUMBER     Memory usage warning threshold (default: 85%)
  --disk NUMBER    Disk usage warning threshold (default: 80%)
  --json           Output report in JSON format
  --help           Display this help message

Exit codes:
  0 = Healthy
  1 = Warning
  2 = Critical error
EOF
}

error() {
    echo "[ERROR] $*" >&2
    exit 2
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --cpu|--mem|--disk)
            [[ $# -ge 2 ]] || error "Missing value for $1"
            [[ "$2" =~ ^[0-9]+$ ]] || error "Invalid threshold: $2"
            (( 10#$2 <= 100 )) || error "Threshold must be between 0 and 100"

            case "$1" in
                --cpu) CPU_THRESHOLD=$((10#$2)) ;;
                --mem) MEM_THRESHOLD=$((10#$2)) ;;
                --disk) DISK_THRESHOLD=$((10#$2)) ;;
            esac
            shift 2
            ;;
        --json)
            JSON_OUTPUT=true
            shift
            ;;
        --help|-h)
            usage
            exit 0
            ;;
        *)
            error "Unknown option: $1"
            ;;
    esac
done

for command in awk df ps jq stat; do
    command -v "$command" >/dev/null 2>&1 || error "Required command not found: $command"
done

rotate_log() {
    [[ -f "$LOG_FILE" ]] || return 0

    local size
    size=$(stat -c%s "$LOG_FILE") || error "Cannot read log size"

    (( size < MAX_LOG_SIZE )) && return 0

    local i
    for ((i=MAX_BACKUPS; i>=1; i--)); do
        if (( i == MAX_BACKUPS )); then
            rm -f "${LOG_FILE}.${i}"
        elif [[ -f "${LOG_FILE}.${i}" ]]; then
            mv "${LOG_FILE}.${i}" "${LOG_FILE}.$((i+1))"
        fi
    done

    mv "$LOG_FILE" "${LOG_FILE}.1"
}

# CPU usage calculation
read -r _ user nice system idle iowait irq softirq steal _ < /proc/stat
idle_before=$((idle + iowait))
total_before=$((user + nice + system + idle + iowait + irq + softirq + steal))

sleep 1

read -r _ user nice system idle iowait irq softirq steal _ < /proc/stat
idle_after=$((idle + iowait))
total_after=$((user + nice + system + idle + iowait + irq + softirq + steal))

total_diff=$((total_after - total_before))
idle_diff=$((idle_after - idle_before))

(( total_diff > 0 )) || error "Unable to calculate CPU usage"

CPU_USAGE=$(awk -v t="$total_diff" -v i="$idle_diff" \
    'BEGIN {printf "%.2f", (t-i)*100/t}')

# Memory usage
read -r MEM_TOTAL MEM_AVAILABLE < <(
    awk '/MemTotal:/ {total=$2} /MemAvailable:/ {available=$2}
         END {print total, available}' /proc/meminfo
)

(( MEM_TOTAL > 0 )) || error "Unable to read memory information"

MEM_USAGE=$(awk -v t="$MEM_TOTAL" -v a="$MEM_AVAILABLE" \
    'BEGIN {printf "%.2f", (t-a)*100/t}')

# Disk usage: all mounted filesystems
DISK_JSON=$(
    df -P -T -x tmpfs -x devtmpfs |
    awk 'NR>1 {
        printf "{\"filesystem\":\"%s\",\"type\":\"%s\",\"size\":\"%s\",\"used\":\"%s\",\"available\":\"%s\",\"usage\":%d,\"mount\":\"%s\"}\n",
        $1,$2,$3,$4,$5,$6,$7
    }' |
    jq -s .
)

DISK_MAX=$(df -P -x tmpfs -x devtmpfs |
    awk 'NR>1 {gsub("%","",$5); if ($5>max) max=$5}
         END {print max+0}')

# Load average
read -r LOAD_1 LOAD_5 LOAD_15 _ < /proc/loadavg

# Top five memory-consuming processes
PROCESS_JSON=$(
    ps -eo pid=,comm=,%mem= --sort=-%mem |
    awk 'NR<=5 {
        pid=$1
        memory=$NF
        $1=""
        $NF=""
        sub(/^ +/, "")
        sub(/ +$/, "")
        printf "{\"pid\":%s,\"process\":\"%s\",\"memory_percent\":%s}\n",
            pid, $0, memory
    }' |
    jq -s .
)

# Threshold checks
WARNINGS=0

if awk -v a="$CPU_USAGE" -v b="$CPU_THRESHOLD" 'BEGIN {exit !(a>b)}'; then
    echo "[WARNING] CPU usage is ${CPU_USAGE}%" >&2
    WARNINGS=1
fi

if awk -v a="$MEM_USAGE" -v b="$MEM_THRESHOLD" 'BEGIN {exit !(a>b)}'; then
    echo "[WARNING] Memory usage is ${MEM_USAGE}%" >&2
    WARNINGS=1
fi

if (( DISK_MAX > DISK_THRESHOLD )); then
    echo "[WARNING] Disk usage is ${DISK_MAX}%" >&2
    WARNINGS=1
fi

TIMESTAMP=$(date --iso-8601=seconds)

# Build report
if [[ "$JSON_OUTPUT" == true ]]; then
    REPORT=$(jq -n \
        --arg timestamp "$TIMESTAMP" \
        --argjson cpu "$CPU_USAGE" \
        --argjson memory "$MEM_USAGE" \
        --argjson disk "$DISK_JSON" \
        --arg load1 "$LOAD_1" \
        --arg load5 "$LOAD_5" \
        --arg load15 "$LOAD_15" \
        --argjson processes "$PROCESS_JSON" \
        --argjson status "$WARNINGS" \
        '{
            timestamp: $timestamp,
            cpu_usage: $cpu,
            memory_usage: $memory,
            disk_filesystems: $disk,
            load_average: {
                one_minute: $load1,
                five_minutes: $load5,
                fifteen_minutes: $load15
            },
            top_5_memory_processes: $processes,
            warning: ($status == 1)
        }'
    ) || error "Could not generate JSON report"
else
    REPORT=$(cat <<EOF
Timestamp: $TIMESTAMP
CPU Usage: ${CPU_USAGE}%
Memory Usage: ${MEM_USAGE}%
Disk Usage (all mounted filesystems):
$(df -h -x tmpfs -x devtmpfs)
Load Average: $LOAD_1 $LOAD_5 $LOAD_15
Top 5 Processes by Memory:
$(ps -eo pid,comm,%mem --sort=-%mem | head -n 6)
EOF
)
fi

rotate_log

printf '%s\n' "$REPORT" >> "$LOG_FILE"
printf '%s\n' "$REPORT"

if (( WARNINGS == 1 )); then
    exit 1
fi

exit 0
