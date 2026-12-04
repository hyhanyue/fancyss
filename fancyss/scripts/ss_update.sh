#!/bin/sh

# fancyss script for asuswrt/merlin based router with software center

source /koolshare/scripts/ss_base.sh
. /koolshare/scripts/ss_release.sh
mkdir -p /tmp/upload
alias echo_date='echo 【$(TZ=UTC-8 date -R +%Y%m%d\ %X)】:'
main_url="${FANCYSS_RELEASE_BRANCH}/packages"

# --------------------------------------
# 6.x.4708			2.6.36.4		arm
# 7.14.114.x		2.6.36.4		arm
# hnd				4.1.27			hnd hnd_v8
# axhnd 			4.1.51			hnd hnd_v8
# axhnd.675x 		4.1.52			hnd hnd_v8
# p1axhnd.675x		4.1.27			hnd hnd_v8
# 5.04axhnd.675x	4.19.183		hnd hnd_v8
# qca (RT-AX89X)	4.4.60			qca
# mtk (TX-AX6000)	5.4.182			mtk
# --------------------------------------

run(){
	env -i PATH=${PATH} "$@"
}

# arm hnd hnd_v8 qca mtk
PLATFORM=$(get_pkg_arch)
PKGTYPE=$(get_pkg_type)
MD5NAME=md5_${PLATFORM}_${PKGTYPE}
PACKAGE=fancyss_${PLATFORM}_${PKGTYPE}
VERSION=version.json.js

install_fancyss(){
	echo_date "开始解压压缩包..."
	tar -zxf shadowsocks.tar.gz
	chmod a+x /tmp/shadowsocks/install.sh
	echo_date "开始安装更新文件..."
	echo "$$" >/tmp/fancyss_self_update_installing
	sh /tmp/shadowsocks/install.sh
	rm -rf /tmp/shadowsocks*
}

restart_websocketd_after_update(){
	[ -f "/tmp/fancyss_pending_websocketd_restart" ] && return 0
	rm -f /tmp/fancyss_self_update_installing >/dev/null 2>&1
	rm -rf /tmp/fancyss_deferred_websocketd >/dev/null 2>&1
	return 0
}

update_ss(){
	echo_date "更新过程中请不要刷新本页面或者关闭路由等，不然可能导致问题！"
	echo_date "检查科学上网插件更新，发布仓库：${FANCYSS_RELEASE_REPO}"
	echo_date "检测主服务器在线版本号..."
	echo_date "地址：${main_url}/${VERSION}"
	
	if [ ! -L "/tmp/curl-update" ];then
		ln -sf /koolshare/bin/curl-fancyss /tmp/curl-update
	fi

	SOCKS5_OPEN=$(netstat -nlp 2>/dev/null|grep -w "23456"|grep -Eo "v2ray|xray|naive|tuic|anytls-zig")
	if [ -n "${SOCKS5_OPEN}" ];then
		run /tmp/curl-update -4fsk -L --connect-timeout 5 --max-time 120 --retry 3 --retry-delay 1 -x socks5h://127.0.0.1:23456 ${main_url}/${VERSION} >/tmp/version.json.js
	else
		run /tmp/curl-update -4fsk -L --connect-timeout 5 --max-time 120 --retry 3 --retry-delay 1 ${main_url}/${VERSION} >/tmp/version.json.js
	fi	
	
	if [ "$?" != "0" ];then
		echo_date "没有检测到主服务器在线版本号，访问github服务器可能有点问题！"
		echo "XU6J03M6"
		exit 1
	fi
	if ! fancyss_version_online=$(run jq -er --arg repo "${FANCYSS_RELEASE_REPO}" --arg checksum "${MD5NAME}" '
		select(.name == "fancyss" and .repository == $repo)
		| select(.[$checksum] | strings | test("^[0-9a-f]{32}$"))
		| .version | strings | select(test("^[0-9]+[.][0-9]+[.][0-9]+$"))
	' /tmp/version.json.js); then
		echo_date "版本清单无效或缺少当前机型的安装包，已停止更新。"
		echo "XU6J03M6"
		exit 1
	fi
	fancyss_md5_online=$(run jq -r --arg checksum "${MD5NAME}" '.[$checksum]' /tmp/version.json.js)
	local_version=$(cat /koolshare/ss/version 2>/dev/null)
	local_version=${local_version:-${ss_basic_version_local:-0.0.0}}
	echo_date "${FANCYSS_RELEASE_REPO} 最新版本：${fancyss_version_online}，本地版本：${local_version}"
	dbus set ss_basic_version_web="${fancyss_version_online}"
	if run jq -ne --arg online "${fancyss_version_online}" --arg installed "${local_version}" '
		def parts: split(".") | map(tonumber);
		($online | parts) > ($installed | parts)
	'; then
		package_url="${FANCYSS_RELEASE_RAW}/v${fancyss_version_online}/packages/${PACKAGE}.tar.gz"
		cd /tmp || exit 1
		rm -f "/tmp/${PACKAGE}.tar.gz"
		echo_date "开启下载进程，从主服务器上下载更新包..."
		echo_date "下载链接：${package_url}"
		if [ -n "${SOCKS5_OPEN}" ];then
			run /tmp/curl-update -4fk -L --connect-timeout 5 --max-time 120 --retry 3 --retry-delay 1 -x socks5h://127.0.0.1:23456 "${package_url}" --output "/tmp/${PACKAGE}.tar.gz"
		else
			run /tmp/curl-update -4fk -L --connect-timeout 5 --max-time 120 --retry 3 --retry-delay 1 "${package_url}" --output "/tmp/${PACKAGE}.tar.gz"
		fi
		
		if [ "$?" != "0" ];then
			rm -rf /tmp/${PACKAGE}.tar.gz
			wget -t 3 --no-check-certificate --timeout=5 -O "/tmp/${PACKAGE}.tar.gz" "${package_url}"
		fi
		
		if [ "$?" != "0" ];then
			echo_date "下载失败！请检查你的网络！"
			echo "XU6J03M6"
			exit 1
		fi
		echo_date "${PACKAGE}.tar.gz 下载成功！"
		mv ${PACKAGE}.tar.gz shadowsocks.tar.gz
		fancyss_size_download=$(ls -lh /tmp/shadowsocks.tar.gz |awk '{print $5}')
		fancyss_md5_download=$(md5sum /tmp/shadowsocks.tar.gz | sed 's/ /\n/g'| sed -n 1p)
		echo_date "安装包大小：${fancyss_size_download}"
		echo_date "安装包md5校验值：${fancyss_md5_download}"
		echo_date "安装包在线md5：${fancyss_md5_online}"
		if [ "${fancyss_md5_download}" != "${fancyss_md5_online}" ]; then
			echo_date "更新包md5校验不一致！估计是下载的时候出了什么状况，请等待一会儿再试..."
			rm -rf /tmp/shadowsocks* >/dev/null 2>&1
		else
			echo_date "更新包md5校验一致！ 开始安装！..."
			install_fancyss
		fi
	else
		echo_date "当前已是此仓库的最新版本或更高版本。"
		echo_date "退出插件更新!"
	fi
}


case $2 in
update)
	true > /tmp/upload/ss_log.txt
	http_response "$1"
	(
		update_ss >> /tmp/upload/ss_log.txt 2>&1
		echo XU6J03M6 >> /tmp/upload/ss_log.txt
		restart_websocketd_after_update
	) &
	;;
esac
