"""Exercise the router's HY2 startup and Webtest config generators with optional bandwidth."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

from anytls_pin import functions


FANCYSS = Path(os.environ.get("FANCYSS_ROOT", Path(__file__).resolve().parents[1] / "fancyss"))
ACTIVE = FANCYSS / "ss/ssconfig.sh"
WEBTEST = FANCYSS / "scripts/ss_webtest_gen.sh"


def startup(folder, up, down, algorithm):
    script = functions(FANCYSS / "scripts/ss_base.sh", "number_test")
    script += functions(ACTIVE, "get_function_switch", "get_value_empty", "get_value_speed",
                        "get_value_congestion", "get_hy2_port", "get_hy2_udphop_port",
                        "get_hy2_quic_params", "append_hy2_finalmask", "creat_hy2_json")
    script = script.replace("/tmp/hy2_para_tmp.txt", "./validation.log")
    script += '''
echo_date() { :; }
run() { "$@"; }
close_in_five() { exit 42; }
gen_xray_dns_inbound() { :; }
append_xray_ipv6_tproxy_inbound() { :; }
WEB_ACTION=start
LINUX_VER=54
HY2_CONFIG_TEMP=building.json
HY2_CONFIG_FILE=client.json
ss_basic_server=127.0.0.1
ss_basic_hy2_server=127.0.0.1
ss_basic_hy2_port=38443
ss_basic_hy2_sni=localhost
ss_basic_hy2_pass=test-password
ss_basic_hy2_up="$1"
ss_basic_hy2_dl="$2"
ss_basic_hy2_cg="$3"
creat_hy2_json
'''
    return subprocess.run(["bash", "-c", script, "test", up, down, algorithm],
                          cwd=folder, capture_output=True, text=True, timeout=15)


class Hy2Bandwidth(unittest.TestCase):
    def test_startup_and_webtest_agree(self):
        webtest = functions(WEBTEST, "wt_get_value_speed", "wt_get_value_congestion",
                            "wt_get_hy2_udphop_port", "wt_get_hy2_quic_params")
        for up, down, selected, expected in (
                ("", "", "", "bbr"), ("", "", "force-brutal", "bbr"),
                ("25", "150", "", "brutal"), ("100", "100", "brutal", "brutal"),
                ("15", "90", "reno", "reno")):
            with self.subTest(up=up, down=down, selected=selected), tempfile.TemporaryDirectory() as folder:
                result = startup(folder, up, down, selected)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stderr, "")
                config = json.loads((Path(folder) / "client.json").read_text())
                actual = config["outbounds"][0]["streamSettings"]["finalmask"]["quicParams"]
                params = {"congestion": expected}
                if up:
                    params.update(brutalUp=up + "mbps", brutalDown=down + "mbps")
                self.assertEqual(actual, params)
                probe = subprocess.check_output(["dash", "-c", webtest + 'wt_get_hy2_quic_params "$@"',
                                                 "test", up, down, selected, "38443"], text=True)
                self.assertEqual(json.loads(probe), params)

    def test_invalid_values_leave_the_previous_config_available(self):
        for up, down in (("100", ""), ("", "50"), ("-1", "10"), ("20 Mbps", "50"), ("20", "1.5")):
            with self.subTest(up=up, down=down), tempfile.TemporaryDirectory() as folder:
                previous = Path(folder) / "client.json"
                previous.write_text("previous")
                self.assertEqual(startup(folder, up, down, "").returncode, 42)
                self.assertEqual(previous.read_text(), "previous")


if __name__ == "__main__":
    unittest.main()
