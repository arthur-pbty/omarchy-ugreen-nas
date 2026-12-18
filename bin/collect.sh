#!/bin/bash
# Runs ON the NAS: the plugin pipes it over SSH (`ssh nas bash -s < collect.sh`).
# Prints one record per line, fields separated by tabs, first field the record
# type. Everything is read from /proc and /sys without root; docker and SMART
# are tried through `sudo -n` and simply left out when no sudo rule allows them.
export LC_ALL=C
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# One field: no tabs, no newlines, bounded length.
f() { printf '%s' "$1" | tr '\t\r\n' '   ' | cut -c1-160; }
emit() {
  local out="" first=1 x
  for x in "$@"; do
    if ((first)); then out=$(f "$x"); first=0; else out+=$'\t'$(f "$x"); fi
  done
  printf '%s\n' "$out"
}
t() { timeout 6 "$@" 2>/dev/null; }

# ---- identity
os=$(. /etc/os-release 2>/dev/null; echo "$PRETTY_NAME")
cpu_model=$(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2- | sed 's/^ *//')
emit host "$(hostname)" "$(cat /sys/class/dmi/id/product_name 2>/dev/null)" "$os" "$(uname -r)" \
  "$(cut -d. -f1 /proc/uptime)" "$cpu_model" "$(nproc)"

# ---- two samples one second apart: CPU usage and network throughput
iface=$(ip route show default 2>/dev/null | awk '{for(i=1;i<NF;i++) if($i=="dev"){print $(i+1); exit}}')
[ -n "$iface" ] || iface=eth0
cpu_sample() { awk '/^cpu /{idle=$5+$6; tot=0; for(i=2;i<=NF;i++) tot+=$i; print tot, idle}' /proc/stat; }
net_sample() { echo "$(cat /sys/class/net/$iface/statistics/rx_bytes 2>/dev/null || echo 0) $(cat /sys/class/net/$iface/statistics/tx_bytes 2>/dev/null || echo 0)"; }
read -r t1 i1 <<<"$(cpu_sample)"; read -r r1 x1 <<<"$(net_sample)"
sleep 1
read -r t2 i2 <<<"$(cpu_sample)"; read -r r2 x2 <<<"$(net_sample)"
dt=$((t2 - t1)); ((dt > 0)) || dt=1
emit cpu $(( (100 * (dt - (i2 - i1))) / dt )) $(cut -d' ' -f1-3 /proc/loadavg)

ip4=$(ip -4 -o addr show dev "$iface" 2>/dev/null | awk '{print $4; exit}')
emit net "$iface" "$ip4" "$(cat /sys/class/net/$iface/address 2>/dev/null)" \
  "$(cat /sys/class/net/$iface/speed 2>/dev/null)" $((r2 - r1)) $((x2 - x1)) "$r2" "$x2"

# ---- memory (kB)
awk '/^MemTotal:/{mt=$2} /^MemAvailable:/{ma=$2} /^SwapTotal:/{st=$2} /^SwapFree:/{sf=$2}
     END{printf "mem\t%d\t%d\t%d\t%d\n", mt, ma, st, sf}' /proc/meminfo

# ---- sensors
for h in /sys/class/hwmon/hwmon*; do
  name=$(cat "$h/name" 2>/dev/null)
  max=0
  for ti in "$h"/temp*_input; do
    [ -r "$ti" ] || continue
    v=$(cat "$ti" 2>/dev/null) || continue
    ((v > max)) && max=$v
  done
  ((max > 0)) && emit temp "$name" $((max / 1000))
  for fi in "$h"/fan*_input; do
    [ -r "$fi" ] || continue
    emit fan "$name" "$(basename "$fi" _input)" "$(cat "$fi" 2>/dev/null)"
  done
done

# ---- volumes
df -P -B1 2>/dev/null | awk '$6 ~ /^\/volume[0-9]+$/ {printf "vol\t%s\t%s\t%s\t%s\n", $6, $2, $3, $4}'

# ---- RAID arrays
awk '
  /^md[0-9]+ :/ { if (name) print out; name=$1; level=""; for(i=4;i<=NF;i++) if($i ~ /^raid/){level=$i}
                  state=$3; devs=""; for(i=5;i<=NF;i++) if($i ~ /\[/){d=$i; sub(/\[.*/,"",d); devs=devs (devs?",":"") d}
                  out="raid\t" name "\t" level "\t" state "\t" devs "\t\t\t"; next }
  name && /blocks/ { match($0, /\[[0-9]+\/[0-9]+\]/); cnt=substr($0, RSTART+1, RLENGTH-2)
                     match($0, /\[[U_]+\]/); map=substr($0, RSTART+1, RLENGTH-2)
                     out="raid\t" name "\t" level "\t" state "\t" devs "\t" cnt "\t" map "\t"; next }
  name && /(resync|recovery|reshape|check) *=/ { match($0, /(resync|recovery|reshape|check) *= *[0-9.]+%/)
                     s=substr($0, RSTART, RLENGTH); gsub(/ /,"",s); out=out s; next }
  END { if (name) print out }
' /proc/mdstat 2>/dev/null

# ---- root access: only through the omarchy-nas-helper, when sudoers allows
# it without a password (`sudo -n` never prompts or blocks).
HELPER=/usr/local/sbin/omarchy-nas-helper
helper=0
[ -x "$HELPER" ] && sudo -n -l "$HELPER" >/dev/null 2>&1 && helper=1
has() { command -v "$1" >/dev/null 2>&1; }
cap_smart=0; ((helper)) && has smartctl && cap_smart=1
cap_power=$helper
docker_mode=""
if has docker && t docker info >/dev/null; then docker_mode=direct
elif ((helper)) && has docker; then docker_mode=helper; fi
emit caps "$cap_smart" "$cap_power" "$docker_mode"

# ---- disks
for d in /sys/block/sd* /sys/block/nvme*n*; do
  [ -e "$d" ] || continue
  n=$(basename "$d")
  model=$(cat "$d/device/model" 2>/dev/null | sed 's/ *$//')
  size=$(( $(cat "$d/size" 2>/dev/null || echo 0) * 512 ))
  rota=$(cat "$d/queue/rotational" 2>/dev/null)
  temp=""; health=""; hours=""; realloc=""
  for ti in "$d"/device/hwmon/hwmon*/temp1_input "$d"/device/hwmon*/temp1_input; do
    [ -r "$ti" ] && temp=$(( $(cat "$ti") / 1000 )) && break
  done
  if ((cap_smart)); then
    sm=$(t sudo -n "$HELPER" smart "$n")
    health=$(printf '%s\n' "$sm" | awk -F: '/overall-health|SMART Health Status/{gsub(/ /,"",$2); print $2; exit}')
    [ -n "$temp" ] || temp=$(printf '%s\n' "$sm" | awk '$2=="Temperature_Celsius"||$2=="Airflow_Temperature_Cel"{print $10; exit} /^Temperature:/{print $2; exit}')
    hours=$(printf '%s\n' "$sm" | awk '$2=="Power_On_Hours"{print $10+0; exit} /^Power On Hours:/{gsub(/,/,"",$4); print $4; exit}')
    realloc=$(printf '%s\n' "$sm" | awk '$2=="Reallocated_Sector_Ct"{print $10; exit}')
  fi
  emit disk "$n" "$model" "$size" "$rota" "$temp" "$health" "$hours" "$realloc"
done

# ---- containers
case "$docker_mode" in
  direct) t docker ps -a --format '{{.Names}}\t{{.State}}\t{{.Status}}\t{{.Image}}' ;;
  helper) t sudo -n "$HELPER" docker-ps ;;
esac | head -60 | while IFS=$'\t' read -r cn cs cst ci; do emit ctr "$cn" "$cs" "$cst" "$ci"; done

# ---- shared folders: top-level folders of each volume
for v in /volume*; do
  [ -d "$v" ] || continue
  for s in "$v"/*/; do
    s=${s%/}; b=$(basename "$s")
    case "$b" in @*|.*|lost+found) continue ;; esac
    emit share "$b" "$s"
  done
done | head -40

emit end
