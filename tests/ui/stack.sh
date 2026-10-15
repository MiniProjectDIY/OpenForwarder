#!/bin/sh
# Start or stop the LuCI test stack: ubusd, rpcd, uhttpd (LuCI on
# http://127.0.0.1:8080, root / test), mock modem, mock Pushover, smsforwardd.
#
#   tests/ui/stack.sh start | stop
set -eu

REPO=$(cd "$(dirname "$0")/../.." && pwd)
P=${SMSF_HOST:-$REPO/tests/.host/master}
W=${SMSF_WORK:-$REPO/tests/.work/ui}
DEV=${SMSF_DEVICE:-$W/ttyUSB2}	# path of the simulated modem port (symlink to a pty)
export LD_LIBRARY_PATH=$P/lib

stop() {
	for f in "$W"/*.pid; do
		[ -f "$f" ] || continue
		kill "$(cat "$f")" 2>/dev/null || true
		rm -f "$f"
	done
	sleep 0.5
}

bg() {
	name=$1
	shift
	"$@" > "$W/$name.log" 2>&1 &
	echo $! > "$W/$name.pid"
}

case "${1:-start}" in
stop)
	stop
	exit 0
	;;
start) ;;
*)
	echo "usage: $0 start|stop" >&2
	exit 1
	;;
esac

[ -d "$W" ] && stop
rm -rf "$W"
mkdir -p "$W/ucode-lib" /var/run/ubus /var/run/rpcd
ln -s "$REPO/smsforward/files/ucode" "$W/ucode-lib/smsforward"

sh "$(dirname "$0")/install_app.sh"

bg ubusd "$P/sbin/ubusd"
sleep 0.3
bg rpcd "$P/sbin/rpcd" -s /var/run/ubus/ubus.sock
bg modem python3 -I "$REPO/tests/lib/mock_modem.py" "$DEV" "$W/modem.ctl"
bg pushover python3 -I "$REPO/tests/lib/mock_pushover.py" 18080 "$W/pushover.jsonl"
sleep 0.5
bg uhttpd "$P/bin/uhttpd" -f -p 127.0.0.1:8080 -h /www -u /ubus \
	-o /cgi-bin/luci -O /usr/share/ucode/luci/uhttpd.uc -t 60

cat > /etc/config/smsforward <<EOF

config smsforward 'main'
	option enabled '1'
	option device '$DEV'
	option interval '30'
	option mode 'archive'
	list storage 'SM'
	list storage 'ME'
	option concat_timeout '600'
	option max_messages '500'
	option store_dir '$W/store'
	option at_timeout '8'
	option ensure_cnmi '1'
	option push_existing '0'
	option debug '0'

config pushover 'pushover'
	option enabled '1'
	option token 'azGDORePK8gMaC0QOYAMyEEuzJnyUi'
	option user 'uQiRzpo4DXghDmr9QzzfQu27cmVRsG'
	option title '{sender}'
	option priority '0'
	option max_retries '10'
EOF

SMSFORWARD_PUSHOVER_URL=http://127.0.0.1:18080/1/messages.json \
	bg daemon "$P/bin/ucode" -S -L "$P/lib/ucode" -L "$W/ucode-lib" "$REPO/smsforward/files/smsforwardd"
sleep 1
echo "stack running: http://127.0.0.1:8080/cgi-bin/luci (root / test), logs in $W"
