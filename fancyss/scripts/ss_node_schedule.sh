#!/bin/sh

# The service builds the table under its normal lock. Cron only reads it.
FSS_SCHEDULE_TABLE=/tmp/fancyss_node_schedule.rules
FSS_SCHEDULE_STAMP=/tmp/fancyss_node_schedule.slot

fss_schedule_clear() {
	rm -f "${FSS_SCHEDULE_TABLE}" "${FSS_SCHEDULE_STAMP}"
}

fss_schedule_prepare() {
	local tmp="${FSS_SCHEDULE_TABLE}.$$"
	if [ "${ss_basic_enable}" != "1" ] || [ "${ss_basic_node_schedule_enable}" != "1" ]; then
		fss_schedule_clear
		return
	fi
	# One row per daily window: start minute, duration, node ID, identity, encoded name.
	if printf '%s' "${ss_basic_node_schedule_rules}" | base64 -d | jq -er '
		def minute:
			if type == "string" and test("^([01][0-9]|2[0-3]):[0-5][0-9]$")
			then split(":") | map(tonumber) | .[0] * 60 + .[1]
			else error("invalid time") end;
		map(.start |= minute | .end |= (if . == "" then null else minute end)) | sort_by(.start)
		| . as $rules | length as $n | range(0; $n) as $i | .[$i]
		| (if $n == 1 then 1440 else (($rules[($i+1)%$n].start - .start + 1440) % 1440) end) as $next
		| (if .end == null then $next else ((.end - .start + 1440) % 1440) end) as $duration
		| if ($duration == 0 or $duration > $next or (.id | test("^[1-9][0-9]*$") | not)
			or (.identity | test("^[a-zA-Z0-9_-]*$") | not) or (.name | type != "string"))
		  then error("invalid window or node") else . end
		| [.start, $duration, .id, .identity, (.name | @base64)] | join("|")
	' > "${tmp}" && [ -s "${tmp}" ] && mv -f "${tmp}" "${FSS_SCHEDULE_TABLE}"; then
		return 0
	fi
	rm -f "${tmp}"
	fss_schedule_clear
	logger -t fancyss "节点时间表无效，已跳过自动切换。"
}

fss_schedule_due() {
	[ -s "${FSS_SCHEDULE_TABLE}" ] || return 1
	local slot last=""
	slot=$(awk -F '|' -v clock="$(date '+%Y %j %H %M')" '
		BEGIN {
			split(clock, t, " ")
			# Local calendar day of the start, including across New Year and DST.
			y = t[1] - 1
			day = 365*y + int(y/4) - int(y/100) + int(y/400) + t[2]
			now = t[3]*60 + t[4]
		}
		(now - $1 + 1440) % 1440 < $2 {
			print (day - (now < $1)) "|" $0
			exit
		}
	' "${FSS_SCHEDULE_TABLE}") || return 1
	[ -n "${slot}" ] || return 1
	[ ! -f "${FSS_SCHEDULE_STAMP}" ] || IFS= read -r last < "${FSS_SCHEDULE_STAMP}"
	[ "${slot}" != "${last}" ] || return 1
	printf '%s\n' "${slot}"
}

fss_schedule_mark() {
	printf '%s\n' "$1" > "${FSS_SCHEDULE_STAMP}.$$" && mv -f "${FSS_SCHEDULE_STAMP}.$$" "${FSS_SCHEDULE_STAMP}"
}

fss_schedule_resolve_node() {
	local id="$1" identity="$2" name="$3" actual="" mapped=""
	if fss_node_id_exists "${id}"; then
		if [ -n "${identity}" ]; then
			actual="$(fss_get_node_identity_by_id "${id}")"
			if [ "${actual}" = "${identity}" ]; then
				echo "${id}"
				return
			fi
		elif [ "$(fss_b64_encode "$(fss_get_node_field_plain "${id}" name)")" = "${name}" ]; then
			echo "${id}"
			return
		fi
	fi
	[ -n "${identity}" ] || return 1
	mapped="$(fss_find_node_id_by_identity "${identity}")" || mapped=""
	if [ -n "${mapped}" ]; then
		echo "${mapped}"
	elif [ -n "${actual}" ] && [ "${identity%%_*}" = "${actual%%_*}" ]; then
		# The same subscription node can receive new connection parameters.
		echo "${id}"
	else
		return 1
	fi
}

fss_schedule_profile_enabled() (
	[ "$(fss_detect_storage_schema)" = "2" ] || return 0
	local profile json
	profile="$(fss_get_node_profile_id_by_id "$1")"
	[ -n "${profile}" ] || return 0
	. "${KSROOT}/scripts/ss_subscribe_profile_lib.sh"
	json="$(subprof_dbus_get_json_by_key "$(subprof_profile_key "${profile}")")" || return 0
	printf '%s' "${json}" | jq -e '.enabled != false' >/dev/null
)

# Return success only when the running service needs to apply a node change.
fss_schedule_select() {
	local slot day start duration id identity name target current running last=""
	slot="$(fss_schedule_due)" || return 1
	IFS='|' read -r day start duration id identity name <<EOF
${slot}
EOF
	target="$(fss_schedule_resolve_node "${id}" "${identity}" "${name}")" || target=""
	if [ -z "${target}" ] || ! fss_schedule_profile_enabled "${target}"; then
		logger -t fancyss "节点时间表中的节点 #${id} 已失效，本时段沿用当前节点。"
		fss_schedule_mark "${slot}"
		return 1
	fi
	if [ "${ss_basic_mode}" = "7" ]; then
		if ! fss_require_shunt_lib || ! fss_shunt_node_supported "${target}"; then
			logger -t fancyss "节点 #${target} 不支持当前分流模式，本时段沿用当前节点。"
			fss_schedule_mark "${slot}"
			return 1
		fi
	fi
	if [ "$(fss_detect_storage_schema)" = "2" ]; then
		current="$(dbus get fss_node_current)"
	else
		current="$(dbus get ssconf_basic_node)"
	fi
	running="$(sed -n '4p' /tmp/upload/fancyss_node_name.txt 2>/dev/null)" || running=""
	[ ! -f "${FSS_SCHEDULE_STAMP}" ] || IFS= read -r last < "${FSS_SCHEDULE_STAMP}"
	if [ "${target}" = "${current}" ] && [ "${target}" = "${running:-${current}}" ] && [ "${last}" != "pending|${slot}" ]; then
		fss_schedule_mark "${slot}"
		return 1
	fi
	fss_schedule_mark "pending|${slot}" || return 1
	fss_set_current_node_id "${target}" || return 1
	[ "$(fss_get_current_node_id)" = "${target}" ] || return 1
	if [ "${ss_basic_mode}" = "7" ] && ! fss_shunt_target_is_direct "${ss_basic_shunt_default_node}"; then
		ss_basic_shunt_default_node="${target}"
		ss_basic_shunt_default_node_identity="$(fss_get_node_identity_by_id "${target}")"
		dbus set "ss_basic_shunt_default_node=${target}" || return 1
		dbus set "ss_basic_shunt_default_node_identity=${ss_basic_shunt_default_node_identity}" || return 1
		ss_basic_shunt_rule_ts="$(fss_next_ts_ms "${ss_basic_shunt_rule_ts}")"
		dbus set "ss_basic_shunt_rule_ts=${ss_basic_shunt_rule_ts}" || return 1
	fi
	FSS_SCHEDULE_APPLY="${slot}"
	logger -t fancyss "按时间表切换到节点 #${target}。"
	return 0
}

if [ "${0##*/}" = "ss_node_schedule.sh" ] && [ "$1" = "tick" ]; then
	fss_schedule_due >/dev/null || exit 0
	exec /bin/sh /koolshare/ss/ssconfig.sh scheduled_node
fi
