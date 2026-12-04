#!/bin/sh
# Run with BusyBox ash or dash. Only the clock and router services are simulated.
set -e
repo=$(cd "$(dirname "$0")/.." && pwd)
scratch=$(mktemp -d "${TMPDIR:-/tmp}/fancyss-schedule.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/db"
KSROOT="$repo/fancyss"
dbus() {
	local key file
	case "$1" in
		get) if [ -f "$scratch/db/$2" ]; then cat "$scratch/db/$2"; fi ;;
		set) printf '%s' "${2#*=}" > "$scratch/db/${2%%=*}" ;;
		remove) rm -f "$scratch/db/$2" ;;
		list)
			for file in "$scratch/db/$2"*; do
				[ -f "$file" ] || continue
				key=${file##*/}
				printf '%s=%s\n' "$key" "$(cat "$file")"
			done ;;
	esac
}
date() { printf '%s\n' "$clock"; }
logger() { :; }
fail() { echo "FAIL: $*" >&2; exit 1; }
. "$KSROOT/scripts/ss_node_common.sh"
. "$KSROOT/scripts/ss_node_schedule.sh"
FSS_SCHEDULE_TABLE="$scratch/rules"
FSS_SCHEDULE_STAMP="$scratch/slot"
ss_basic_enable=1
ss_basic_node_schedule_enable=1
ss_basic_mode=2
dbus set fss_data_schema=2
dbus set fss_node_order=1,2,3
node() {
	local id="$1" json
	json=$(jq -nc --arg id "$id" --arg identity "$2" --arg profile "$3" '
		{_id:$id, _identity:$identity, _profile_id:$profile, _source:"subscribe", _airport_identity:"test",
		 _source_scope:"test", name:("Node "+$id), type:"4"}')
	dbus set "fss_node_$id=$(fss_b64_encode "$json")"
}
node 1 abc_aaa ""
node 2 def_bbb ""
node 3 fed_ccc ""
fss_set_current_node_id 3
load_rules() {
	ss_basic_node_schedule_rules=$(fss_b64_encode "$1")
	fss_schedule_prepare
}
apply_at() {
	clock="$1"
	fss_schedule_select || fail "expected a switch at $clock"
	[ "$(fss_get_current_node_id)" = "$2" ] || fail "wrong node at $clock"
	fss_schedule_mark "$FSS_SCHEDULE_APPLY"
}
skip_at() {
	clock="$1"
	if fss_schedule_select; then fail "unexpected switch at $clock"; fi
}
rules='[{"start":"08:00","end":"","id":"1","identity":"abc_aaa","name":"白天"},
	{"start":"22:00","end":"06:00","id":"2","identity":"def_bbb","name":"夜间"}]'
load_rules "$rules"
apply_at "2026 365 21 59" 1
apply_at "2026 365 22 00" 2
fss_set_current_node_id 3
skip_at "2027 001 00 00"
skip_at "2027 001 05 59"
skip_at "2027 001 06 00"
[ "$(fss_get_current_node_id)" = 3 ] || fail "manual choice overwritten"
apply_at "2027 001 08 00" 1
rm -f "$FSS_SCHEDULE_STAMP"
apply_at "2027 002 02 00" 2

# Reused IDs, subscription renumbering, refreshed credentials and disabled profiles.
node 1 other_id ""
node 4 abc_aaa ""
dbus set fss_node_order=1,2,3,4
apply_at "2027 002 08 15" 4
dbus remove fss_node_4
dbus set fss_node_order=1,2,3
node 1 abc_new ""
apply_at "2027 003 08 15" 1
node 2 def_bbb profile1
dbus set "ss_subprof_profile1=$(fss_b64_encode '{"enabled":false}')"
skip_at "2027 003 22 11"
node 2 unrelated_id ""
skip_at "2027 004 22 11"
[ "$(fss_get_current_node_id)" = 1 ] || fail "selected a disabled or replaced node"

# A half-applied window is retryable even if D-Bus already has the requested node.
node 2 def_bbb ""
clock="2027 005 22 00"
fss_schedule_select || fail "first switch"
fss_schedule_select || fail "interrupted switch not retried"
fss_schedule_mark "$FSS_SCHEDULE_APPLY"
skip_at "$clock"

# A single time point recurs daily. Legacy numeric IDs must still match the saved name.
dbus set fss_data_schema=1
dbus set ssconf_basic_name_1="傍晚"
dbus set ssconf_basic_name_2="其他"
fss_set_current_node_id 2
load_rules '[{"start":"18:00","end":"","id":"1","identity":"","name":"傍晚"}]'
apply_at "2028 060 08 00" 1
fss_set_current_node_id 2
skip_at "2028 060 17 59"
apply_at "2028 060 18 00" 1
dbus set ssconf_basic_name_1="另一个节点"
skip_at "2028 061 18 01"
load_rules "$(printf '%s' "$rules" | sed 's/06:00/09:00/')" 2>/dev/null
[ ! -e "$FSS_SCHEDULE_TABLE" ] || fail "overlapping windows accepted"
ss_basic_node_schedule_enable=0
load_rules "$rules"
[ ! -e "$FSS_SCHEDULE_TABLE" ] && [ ! -e "$FSS_SCHEDULE_STAMP" ] || fail "disabled schedule retained"
echo "Node schedule tests passed."
