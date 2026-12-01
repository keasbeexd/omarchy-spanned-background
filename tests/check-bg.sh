#!/usr/bin/bash
# Regression tests for bin/check-bg, the gate on paths that arrive over the
# `background` IPC target. Run from anywhere: tests/check-bg.sh
#
# Every case runs under a deadline, so a helper that opened a FIFO would fail
# the test by timing out instead of hanging it.

set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
helper="$here/bin/check-bg"
qml="$here/SpannedBackground.qml"

dir=$(mktemp -d)
trap 'rm -rf -- "$dir"' EXIT

fail=0
run() { /usr/bin/timeout -k 1 3 env -i HOME="$HOME" PATH=/usr/bin "$helper" "$@"; }

expect() {
  local name=$1 want=$2; shift 2
  local got rc
  got=$(run "$@"); rc=$?
  if [ "$rc" -ne 0 ]; then
    printf 'FAIL %s: exit %s\n' "$name" "$rc"; fail=1
  elif [ "$got" != "$want" ]; then
    printf 'FAIL %s: got [%s] want [%s]\n' "$name" "$got" "$want"; fail=1
  else
    printf 'ok   %s\n' "$name"
  fi
}

printf 'x' >"$dir/wall.jpg"
canon=$(readlink -f -- "$dir/wall.jpg")
mkfifo "$dir/fifo.jpg"
mkdir "$dir/dir.jpg"
ln -s "$dir/wall.jpg" "$dir/link.jpg"
ln -s "$dir/fifo.jpg" "$dir/fifolink.jpg"
python3 -I -c 'import socket,sys; s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1])' "$dir/sock.jpg"

expect "regular file accepted"          "	$canon	$canon" "" "$dir/wall.jpg" "$dir/wall.jpg"
expect "file:// URL accepted"           "	$canon	" "" "file://$dir/wall.jpg" ""
expect "symlink resolved to its target" "$canon	$canon	$canon" "$dir/link.jpg" "$dir/link.jpg" "$dir/link.jpg"
expect "FIFO refused"                   "" "" "$dir/fifo.jpg" "$dir/fifo.jpg"
expect "symlink to FIFO refused"        "" "" "$dir/fifolink.jpg" ""
expect "socket refused"                 "" "" "$dir/sock.jpg" ""
expect "character device refused"       "" "" "/dev/null" ""
expect "directory refused"              "" "" "$dir/dir.jpg" ""
expect "missing file refused"           "" "" "$dir/none.jpg" ""
expect "relative path refused"          "" "" "wall.jpg" ""
expect "http URL refused"               "" "" "http://127.0.0.1/wall.jpg" ""
expect "control character refused"      "" "" "$dir/wall.jpg
" ""
expect "refused from and final dropped" "	$canon	" "$dir/fifo.jpg" "$dir/wall.jpg" "/dev/zero"
expect "wrong argument count refused"   "" "$dir/wall.jpg"

# No IPC method may assign a path without going through requestBackground.
ipc=$(/usr/bin/awk '/IpcHandler \{/,/^  \}$/' "$qml")
if printf '%s' "$ipc" | grep -Eq 'root\.(setBackground|transitionBackground|transitionBackgroundWithTheme)\('; then
  echo 'FAIL IPC handler assigns a path without bin/check-bg'; fail=1
else
  echo 'ok   IPC handler routes every path through bin/check-bg'
fi

exit "$fail"
