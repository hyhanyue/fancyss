"""Exercise the router's import, storage, UI and sidecar paths with local fixtures."""

import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1] / "fancyss"
COMMON = ROOT / "scripts/ss_node_common.sh"
SUB = ROOT / "scripts/ss_node_subscribe.sh"
GEN = ROOT / "scripts/ss_webtest_gen.sh"
PROBE = ROOT / "scripts/ss_webtest.sh"
SHUNT = ROOT / "scripts/ss_node_shunt.sh"
ACTIVE = ROOT / "ss/ssconfig.sh"
WEB = ROOT / "webs/Module_shadowsocks.asp"
PIN = "a1" * 32


def functions(path, *names, javascript=False):
    source = path.read_text()
    out = []
    for name in names:
        prefix = "function " if javascript else ""
        m = re.search(r"^" + prefix + name + r"\([^\n]*?\)\s*\{.*?^\}[^\n]*", source, re.M | re.S)
        if not m:
            raise AssertionError(f"missing {path.name} function {name}")
        out.append(m.group())
    return "\n".join(out) + "\n"


class AnyTlsPin(unittest.TestCase):
    def setUp(self):
        self.scratch = tempfile.TemporaryDirectory()
        self.addCleanup(self.scratch.cleanup)
        self.path = Path(self.scratch.name)
        (self.path / "db").mkdir()

    def shell(self, script, *args, ok=True, subscription=False):
        prelude = '''
KSROOT="$PWD"
dbus() {
    local key file
    case "$1" in
    get) [ ! -f "db/$2" ] || cat "db/$2" ;;
    set) printf '%s' "${2#*=}" >"db/${2%%=*}" ;;
    list) for file in db/"$2"*; do
        [ -f "$file" ] || continue
        printf '%s=%s\\n' "${file#db/}" "$(cat "$file")"
    done ;;
    esac
}
echo_date() { :; }
'''
        # Apple's Bash 3 parser cannot source the upstream router's nested case syntax.
        # Use dash for the database library and Bash for the BusyBox-style URI parser.
        library = functions(COMMON, "fss_anytls_pin_normalize", "fss_anytls_verify_args") if subscription else '. "$COMMON" || exit 1'
        interpreter = "bash" if subscription else "dash"
        result = subprocess.run([interpreter, "-c", prelude + "\n" + library + "\n" + script, "fixture", *args],
                                cwd=self.path, env={**os.environ, "COMMON": str(COMMON)},
                                capture_output=True, text=True)
        if ok:
            self.assertEqual(result.returncode, 0, result.stderr)
        return result

    def test_subscription_and_single_uri_import(self):
        script = functions(SUB, "sub_uri_query_value", "sub_uri_bool_value", "sub_uri_query_bool",
                           "sub_uri_split_host_port", "sub_anytls_uri_pin", "add_anytls_node") + '''
urldecode() { python3 -c 'import sys,urllib.parse; sys.stdout.write(urllib.parse.unquote_plus(sys.stdin.read()))'; }
json_init() { :; }
json_add_string() { printf '%s=%s\\n' "$1" "$2"; }
json_write_object() { :; }
filter_nodes() { return 0; }
sub_log_node_success() { :; }
SUB_AI="$3"; DIR="$PWD"; DOMAIN_NAME=test; SUB_SOURCE_TAG=tag
add_anytls_node "$1" "$2"
'''
        def import_uri(*args, **kwargs):
            return self.shell(script, *args, subscription=True, **kwargs)

        for mode in ("1", "2"):
            with self.subTest(mode=mode):
                link = f"p%23word@example.test:8443/?sni=example.test&insecure=1&pcs={PIN.upper()}#Test"
                fields = dict(line.split("=", 1) for line in import_uri(link, mode, "1").stdout.splitlines())
                self.assertEqual((fields["anytls_pcs"], fields["anytls_ai"], fields["anytls_pass"]),
                                 (PIN, "0", "p#word"))
                self.assertEqual((fields["anytls_server"], fields["anytls_port"]), ("example.test", "8443"))
        for query in ("pcs=", "pcs=z" + PIN[1:], f"pcs={PIN}&pcs={'b' * 64}", f"pcs={PIN}%00",
                      f"pcs={PIN}%0a", "certificate_public_key_sha256=spki"):
            result = import_uri("p@host/?insecure=1&" + query, "2", "1", ok=False)
            self.assertNotEqual(result.returncode, 0, query)
            self.assertEqual(result.stdout, "", query)
        encoded = "%61%31" * 32
        for query in (f"p%63s={encoded}", f"pcs={PIN}&pcs={PIN.upper()}"):
            self.assertIn("anytls_pcs=" + PIN, import_uri("p@host/?" + query, "2", "").stdout)
        legacy = import_uri("p@host/?sni=host#remark&insecure=1", "2", "").stdout
        self.assertIn("anytls_ai=\n", legacy)
        self.assertNotIn("anytls_pcs=", legacy)
        self.assertIn("anytls_ai=1\n", import_uri("p@host", "2", "1").stdout)

    def test_dbus_schema_migration_and_backup(self):
        result = self.shell('''
dbus set fss_data_schema=1
dbus set ssconf_basic_type_1=9
dbus set ssconf_basic_name_1=test
dbus set "ssconf_basic_anytls_pcs_1=$1"
dbus set ssconf_basic_anytls_ai_1=1
test "$(fss_get_node_field_plain 1 anytls_pcs)" = "$1" || exit 1
dbus list ssconf_basic_ >legacy
fss_node_legacy_to_v2_json 1 1 test legacy >migrated || exit 1
dbus set fss_data_schema=2
dbus set "fss_node_1=$(fss_b64_encode "$(cat migrated)")"
test "$(fss_get_node_field_plain 1 anytls_pcs)" = "$1" || exit 1
fss_prepare_backup_node_json "$(cat migrated)"
''', PIN)
        data = json.loads(result.stdout)
        self.assertEqual((data["anytls_pcs"], data["anytls_ai"]), (PIN, "0"))

    def test_active_connection(self):
        start = functions(ACTIVE, "anytls_hostport", "start_anytls")
        start = start.replace("/koolshare/bin/anytls-zig", "./anytls-zig").replace("/tmp/anytls_pass", "./pass")
        script = start + '''
touch anytls-zig
run() { echo ok; }
run_bg() { [ "$1" != ./anytls-zig ] || printf '%s\\n' "$@"; }
close_in_five() { :; }
detect_running_status2() { :; }
detect_running_status3() { :; }
ss_basic_anytls_pass=q; ss_basic_anytls_server=host; ss_basic_anytls_sni="sni.test"
ss_basic_anytls_pcs="$1"; ss_basic_anytls_ai="$2"; start_anytls
'''
        for pin, ai, expected in ((PIN.upper(), "1", ["--cert-sha256", PIN]), ("", "1", ["--insecure"]),
                                  ("", "0", ["--verify"])):
            args = self.shell(script, pin, ai).stdout.splitlines()
            self.assertEqual(args[-len(expected):], expected)
            self.assertIn("sni.test", args)
            if pin:
                self.assertNotIn("--insecure", args)
        bad = self.shell(script, "invalid", "1", ok=False)
        self.assertNotEqual(bad.returncode, 0)
        self.assertEqual(bad.stdout, "")

    def test_webtest_cached_and_batch_sidecars(self):
        script = functions(GEN, "wt_shell_quote", "wt_anytls_hostport", "wt_gen_anytls_outbound")
        script += functions(PROBE, "test_13_at") + '''
wt_node_get_plain() { fss_get_node_field_plain "$2" "$1"; }
wt_get_out_file_path() { printf '%s' "$PWD/1_outbounds.json"; }
wt_get_start_file_path() { printf '%s' "$PWD/cache.start"; }
wt_get_stop_file_path() { printf '%s' "$PWD/cache.stop"; }
wt_get_reserved_port() { echo 12345; }
wt_set_batch_state_from_file() { :; }
wt_prepare_protocol_targets_workspace() { :; }
wt_write_pid_hook_scripts() { printf '%s\\n' "$4" >batch.start; }
wt_append_protocol_target_row() { :; }
wt_mark_failed_result() { echo "$1" >failed; }
dbus set fss_data_schema=1
dbus set ssconf_basic_anytls_server_1=host
dbus set ssconf_basic_anytls_pass_1=password
dbus set "ssconf_basic_anytls_pcs_1=$1"
dbus set ssconf_basic_anytls_ai_1=1
TMP2="$PWD"; mkdir -p conf; echo 1 >ids
wt_gen_anytls_outbound 1 test
cached_rc=$?
test_13_at "$PWD/ids" test || exit 1
exit "$cached_rc"
'''
        for pin, flags in ((PIN.upper(), ["--cert-sha256", PIN]), ("", ["--insecure"])):
            self.shell(script, pin)
            for name in ("cache.start", "batch.start"):
                lines = (self.path / name).read_text().splitlines()
                args = shlex.split(next(line for line in lines if "anytls-zig" in line))
                i = args.index(flags[0])
                self.assertEqual(args[i:i + len(flags)], flags)
                if pin:
                    self.assertNotIn("--insecure", args)
                (self.path / name).unlink()
        self.assertNotEqual(self.shell(script, "wrong", ok=False).returncode, 0)
        self.assertEqual((self.path / "failed").read_text(), "1\n")
        self.assertFalse((self.path / "cache.start").exists())
        self.assertFalse((self.path / "batch.start").exists())

    def test_subscription_cache_upgrade(self):
        version = re.search(r'^SUB_PARSED_CACHE_META_SCHEMA="(\d+)"', SUB.read_text(), re.M).group(1)
        script = functions(SUB, "sub_parsed_cache_meta_matches") + '''
SUB_PARSED_CACHE_META_SCHEMA="$1"; SUB_MODE=2
sub_get_parsed_cache_meta_file() { echo cache.meta; }
sub_get_effective_sub_ai() { :; }
sub_get_effective_hy2_context() { :; }
sub_get_airport_mapping_signature() { :; }
printf 'schema_version=%s\\nsub_mode=2\\n' "$2" >cache.meta
sub_parsed_cache_meta_matches sample
'''
        self.assertNotEqual(self.shell(script, version, "2", ok=False).returncode, 0)
        self.shell(script, version, version)

    def test_shunt_refuses_old_cache_and_rotation(self):
        script = functions(SHUNT, "fss_shunt_get_webtest_cache_meta", "fss_shunt_webtest_cache_settings_match",
                           "fss_shunt_runtime_artifact_meta_get", "fss_shunt_runtime_artifacts_ready_for_ids") + '''
FSS_SHUNT_RUNTIME_ARTIFACT_DIR="$PWD"; FSS_WEBTEST_CACHE_GLOBAL_META_FILE="$PWD/cache.meta"
mkdir -p nodes; echo x >nodes/1_outbounds.json; echo 1 >ids
LINUX_VER=54; ss_basic_tfo=0; dbus set fss_node_config_ts=22
printf 'gen_rev=%s\\nnode_config_ts=%s\\nlinux_ver=54\\nss_basic_tfo=0\\n' "$1" "$2" >cache.meta
fss_shunt_webtest_cache_settings_match && echo webtest-fresh
fss_shunt_runtime_artifacts_ready_for_ids ids && echo shunt-fresh
true
'''
        current = self.shell("printf '%s' \"$FSS_WEBTEST_CACHE_GEN_REV\"").stdout
        self.assertEqual(self.shell(script, "20260601_1", "22").stdout, "")
        self.assertEqual(self.shell(script, current, "22").stdout.splitlines(), ["webtest-fresh", "shunt-fresh"])
        self.assertNotIn("shunt-fresh", self.shell(script, current, "21").stdout)

    def test_browser_edit_and_share(self):
        script = functions(WEB, "normalize_anytls_pin", "validate_anytls_form_pin", "build_anytls_standard_link",
                           "is_truthy_share_value", "append_share_query_param", "decode_legacy_anytls_pass_if_needed",
                           "format_share_remote_host", javascript=True)
        script += '''
const assert = require("node:assert/strict");
const pin = "a1".repeat(32);
const fields = {anytls_pcs: {value: pin.toUpperCase(), focus() {}}, anytls_ai: {checked: true}};
function E(key) { return fields[key.replace(/^ss_basic_/, "")]; }
function alert() {}
assert.equal(validate_anytls_form_pin("ss_basic"), true);
assert.equal(fields.anytls_pcs.value, pin);
assert.equal(fields.anytls_ai.checked, false);
fields.anytls_pcs.value = pin + " ";
assert.equal(validate_anytls_form_pin("ss_basic"), false);
const node = {anytls_pass: "p#word", anytls_port: "443", anytls_server: "::1", anytls_ai: "1"};
assert.equal(new URL(build_anytls_standard_link(node)).searchParams.get("insecure"), "1");
node.anytls_pcs = pin.toUpperCase();
const uri = new URL(build_anytls_standard_link(node));
assert.equal(uri.searchParams.get("pcs"), pin);
assert.equal(uri.searchParams.get("insecure"), "0");
assert.equal(decodeURIComponent(uri.username), "p#word");
node.anytls_pcs = "broken";
assert.equal(build_anytls_standard_link(node), 8);
'''
        subprocess.run(["node", "-e", script], cwd=self.path, check=True)


if __name__ == "__main__":
    unittest.main()
